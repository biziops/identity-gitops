package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func managedTestMeta() maaMeta {
	return maaMeta{maaFence: maaFence{AuthorizationID: "aaaaaaaa-0000-0000-0000-000000000001", Version: 4, UserID: "a5881e3d-c8ca-4662-9d0f-bd41b3e79dcd", RuntimeUID: "43aafdd3-a1aa-4e90-9f65-9b0ae08eb436", ProviderSandboxID: "1ec5b2aff241444abfa0540eff315be1", CustodyRef: "credential://agent-session/43aafdd3-a1aa-4e90-9f65-9b0ae08eb436"}, ActorUserID: "bbbbbbbb-0000-0000-0000-000000000001", ExpectedEmail: "aurora@re8ch.com", OrganizationRef: "re8ch", Purpose: "managed-admin-agent", AgentManaged: true, LoginMethod: "one-time-link", State: "login_started"}
}
func TestManagedInputStrictAndTargetEnvelope(t *testing.T) {
	in := agentBootstrapInput{UserID: managedTestMeta().UserID, RuntimeUID: managedTestMeta().RuntimeUID, ProviderSandboxID: "sandbox", OrganizationRef: "re8ch", ExpectedEmail: "aurora@re8ch.com", LoginMethod: "one-time-link", AgentManaged: true, IdempotencyKey: "independent-test-key-0001"}
	raw, _ := json.Marshal(in)
	if _, ok := maaInput(raw); !ok {
		t.Fatal("valid target rejected")
	}
	for _, bad := range []string{string(raw) + `{}`, strings.TrimSuffix(string(raw), "}") + `,"userId":"duplicate"}`, strings.TrimSuffix(string(raw), "}") + `,"password":"forbidden"}`, strings.Replace(string(raw), `"agentManaged":true`, `"agentManaged":null`, 1), strings.Replace(string(raw), `"re8ch"`, `"admin"`, 1), strings.Replace(string(raw), `"one-time-link"`, `"password"`, 1)} {
		if _, ok := maaInput([]byte(bad)); ok {
			t.Fatal("ambiguous or unsupported input accepted")
		}
	}
	in.Apply = true
	in.Action = "revoke"
	in.PlanHash = strings.Repeat("a", 64)
	target := maaTarget(in)
	for _, k := range []string{"apply", "action", "planHash"} {
		if _, exists := target[k]; exists {
			t.Fatal("operation controls leaked into canonical SQL target")
		}
	}
}
func TestManagedPrivateWorkCASAndNoHumanBearer(t *testing.T) {
	for _, mode := range []string{"success", "stale-version", "wrong-target", "forged-proof", "redirect"} {
		t.Run(mode, func(t *testing.T) {
			m := managedTestMeta()
			calls := 0
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				calls++
				if r.Header.Get("Authorization") != "Bearer synthetic-provider-service" {
					t.Error("private SQL lost provider identity")
				}
				if mode == "redirect" {
					http.Redirect(w, r, "/do-not-follow", 307)
					return
				}
				next := m
				next.Version++
				next.State = "recovery"
				if mode == "stale-version" {
					next.Version = m.Version
				}
				if mode == "wrong-target" {
					next.UserID = "cccccccc-0000-0000-0000-000000000001"
				}
				json.NewEncoder(w).Encode(next)
			}))
			defer server.Close()
			old := identityRWURL
			identityRWURL = server.URL
			defer func() { identityRWURL = old }()
			t.Setenv("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "synthetic-provider-service")
			var proof *maaEvidence
			if mode == "forged-proof" {
				p := maaEvidence{maaFence: m.maaFence}
				p.Version--
				proof = &p
			}
			_, err := maaWork(context.Background(), "recovery", "recovery", m, proof)
			if (err == nil) != (mode == "success") {
				t.Fatal("CAS metadata validation failed")
			}
			if mode == "forged-proof" && calls != 0 {
				t.Fatal("unbound custody evidence reached SQL")
			}
			if mode == "redirect" && calls != 1 {
				t.Fatal("private service credential followed redirect")
			}
		})
	}
}
func TestManagedVerifiedSessionMetadataRequiresUUID(t *testing.T) {
	valid := "aaaaaaaa-0000-0000-0000-000000000001"
	for _, id := range []string{valid, "not-a-session", ""} {
		b, _ := json.Marshal(map[string]string{"session_id": id})
		jwt := "header." + base64.RawURLEncoding.EncodeToString(b) + ".signature"
		got := maaVerifiedSessionID(jwt)
		if id == valid && got != valid || id != valid && got != "" {
			t.Fatal("invalid session metadata accepted")
		}
	}
}

func TestManagedNormalOneTimeSessionAndAmbiguousSeal(t *testing.T) {
	for _, mode := range []string{"success", "lost-seal-response", "lost-completion-response"} {
		t.Run(mode, func(t *testing.T) {
			m := managedTestMeta()
			minted, logout, published := 0, 0, false
			sessionID := "cccccccc-0000-0000-0000-000000000001"
			payload, _ := json.Marshal(map[string]string{"session_id": sessionID})
			access := "header." + base64.RawURLEncoding.EncodeToString(payload) + ".signature"
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "application/json")
				switch r.URL.Path {
				case "/admin/users/" + m.UserID:
					if r.Method != "GET" {
						t.Fatal("existing account password mutation attempted")
					}
					json.NewEncoder(w).Encode(map[string]string{"id": m.UserID, "email": m.ExpectedEmail})
				case "/admin/generate_link":
					minted++
					json.NewEncoder(w).Encode(map[string]string{"hashed_token": "synthetic-one-time", "verification_type": "magiclink"})
				case "/verify":
					json.NewEncoder(w).Encode(map[string]any{"access_token": access, "refresh_token": "synthetic-private-refresh", "expires_in": 3600})
				case "/user":
					json.NewEncoder(w).Encode(map[string]string{"id": m.UserID, "email": m.ExpectedEmail})
				case "/rpc/select_active_organization":
					json.NewEncoder(w).Encode(map[string]any{"tenantRef": "re8ch", "active": true})
				case "/internal/managed-agent-session-custody":
					if r.Header.Get("Authorization") != "Bearer human-owner" || r.Header.Get("X-RE8CH-Custody-Service-Token") != "synthetic-custody" {
						t.Error("missing separate provider custody authority")
					}
					var body struct {
						Action  string          `json:"action"`
						Receipt maaMeta         `json:"receipt"`
						Session v2TokenResponse `json:"session"`
					}
					json.NewDecoder(r.Body).Decode(&body)
					if body.Action != "authorize-seal" || body.Session.AccessToken != access || body.Receipt.SessionID != sessionID {
						t.Error("normal session was not bound to seal")
					}
					published = true
					if mode == "lost-seal-response" {
						w.WriteHeader(503)
						return
					}
					json.NewEncoder(w).Encode(maaEvidence{maaFence: m.maaFence, State: "sealed", SessionID: sessionID})
				case "/rpc/managed_admin_agent_work":
					if mode == "lost-completion-response" {
						w.WriteHeader(503)
						return
					}
					next := m
					next.Version++
					next.State = "sealed"
					next.SessionID = sessionID
					json.NewEncoder(w).Encode(next)
				case "/logout":
					logout++
					w.WriteHeader(204)
				default:
					t.Errorf("unexpected authority path %s", r.URL.Path)
					w.WriteHeader(404)
				}
			}))
			defer server.Close()
			oldRW, oldAuth, oldClient := identityRWURL, identityAuthURL, httpClient
			identityRWURL, identityAuthURL, httpClient = server.URL, server.URL, server.Client()
			defer func() { identityRWURL, identityAuthURL, httpClient = oldRW, oldAuth, oldClient }()
			t.Setenv("IDENTITY_AUTH_BACKEND", server.URL)
			t.Setenv("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "synthetic-service")
			t.Setenv("AGENT_SESSION_CUSTODY_SERVICE_TOKEN", "synthetic-custody")
			_, err := maaMintAndSeal(context.Background(), server.URL+"/internal/managed-agent-session-custody", "Bearer human-owner", agentBootstrapInput{}, m)
			if (err == nil) != (mode == "success") || minted != 1 || !published || logout != 0 {
				t.Fatal("normal session issuance or uncertain publication semantics failed", mode, minted, logout, err)
			}
		})
	}
}

func TestManagedPlatformSessionNeverAutoCreatesEntitlement(t *testing.T) {
	for _, mode := range []string{"active", "unsealed", "expired", "wrong-session"} {
		t.Run(mode, func(t *testing.T) {
			m := managedTestMeta()
			// Use an administrator outside the retired Centurion inventory.
			m.UserID = "53c76433-43ad-48da-9638-2d2ccc40d41e"
			sid := "cccccccc-0000-0000-0000-000000000001"
			b, _ := json.Marshal(map[string]string{"session_id": sid})
			access := "header." + base64.RawURLEncoding.EncodeToString(b) + ".signature"
			created := 0
			reads := 0
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				switch r.URL.Path {
				case "/user":
					json.NewEncoder(w).Encode(map[string]string{"id": m.UserID})
				case "/rpc/my_managed_admin_agent_authorization":
					reads++
					expiry := time.Now().Add(time.Hour).UTC().Format(time.RFC3339)
					actualSID := sid
					if mode == "expired" {
						expiry = time.Now().Add(-time.Minute).UTC().Format(time.RFC3339)
					}
					if mode == "wrong-session" {
						actualSID = m.ActorUserID
					}
					json.NewEncoder(w).Encode(map[string]any{"authorized": mode != "unsealed", "userId": m.UserID, "sessionId": actualSID, "role": "admin", "expiresAt": expiry, "grantExpiresAt": expiry})
				case "/rpc/platform_session_entitlement":
					created++
					w.WriteHeader(500)
				default:
					t.Errorf("unexpected path %s", r.URL.Path)
					w.WriteHeader(404)
				}
			}))
			defer server.Close()
			oldRO, oldRW := identityROURL, identityRWURL
			identityROURL, identityRWURL = server.URL, server.URL
			defer func() { identityROURL, identityRWURL = oldRO, oldRW }()
			t.Setenv("IDENTITY_USER_URL", server.URL+"/user")
			response := v2PlatformSession(&testEvent{method: "GET", headers: map[string]string{"Authorization": "Bearer " + access}})
			if (response.StatusCode == 200) != (mode == "active") || created != 0 || reads != 1 {
				t.Fatal("managed session bypassed current authority or auto-created a decision", response.StatusCode, created, reads)
			}
		})
	}
}

func TestManagedRenewalClaimBounds(t *testing.T) {
	now := time.Date(2030, 1, 1, 0, 0, 0, 0, time.UTC)
	m := managedTestMeta()
	m.State = "refreshing"
	m.SessionID = "cccccccc-0000-0000-0000-000000000001"
	m.LeaseUntil = now.Add(time.Minute).Format(time.RFC3339Nano)
	m.StandingGrantUntil = now.Add(time.Hour).Format(time.RFC3339Nano)
	m.RefreshCeiling = m.StandingGrantUntil
	if !m.renewableAt(now) || m.renewableAt(now.Add(time.Minute)) {
		t.Fatal("claim must stop at the current lease boundary")
	}
	for _, ceiling := range []string{"", "invalid", m.LeaseUntil, now.Add(time.Hour + time.Nanosecond).Format(time.RFC3339Nano)} {
		m.RefreshCeiling = ceiling
		if m.renewableAt(now) {
			t.Fatalf("accepted invalid ceiling %q", ceiling)
		}
	}
}
