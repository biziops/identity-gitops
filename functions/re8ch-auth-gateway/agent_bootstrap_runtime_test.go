package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestAgentBootstrapRuntimeLifecycle(t *testing.T) {
	for _, scenario := range []string{"success", "not-admin", "identity-ineligible", "custody-unavailable", "seal-failure", "wrong-session-user", "wrong-runtime-ack", "replay", "cleanup-retry", "plan-correction", "one-time-link", "independent"} {
		t.Run(scenario, func(t *testing.T) {
			const actor = "11111111-1111-1111-1111-111111111111"
			const subject = "22222222-2222-2222-2222-222222222222"
			const runtime = "33333333-3333-3333-3333-333333333333"
			const bearer = "synthetic-agent-bearer-never-return"
			const refresh = "synthetic-agent-refresh-never-return"
			const hash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
			state := "planned"
			if scenario == "replay" {
				state = "sealed"
			}
			passwordWrites, logouts, seals := 0, 0, 0
			revokeAttempts := 0
			cancellations := 0
			var generated string
			expiry := time.Now().Add(30 * time.Minute).UTC().Format(time.RFC3339)
			receipt := func(status string) agentBootstrapReceipt {
				return agentBootstrapReceipt{State: status, PlanHash: hash, CustodyRef: "credential://agent-session/" + runtime, ExpiresAt: expiry}
			}
			authority := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "application/json")
				switch r.URL.Path {
				case "/user":
					id := actor
					if r.Header.Get("Authorization") == "Bearer "+bearer {
						id = subject
						if scenario == "wrong-session-user" {
							id = actor
						}
					}
					fmt.Fprintf(w, `{"id":%q}`, id)
				case "/rpc/platform_session_entitlement":
					json.NewEncoder(w).Encode(map[string]any{"subject": actor, "sessionId": "admin-session", "platformAdmin": scenario != "not-admin"})
				case "/rpc/platform_agent_session_bootstrap":
					if r.Header.Get("Authorization") != "Bearer human-admin" {
						t.Error("identity authority lost human actor")
					}
					if r.Header.Get("X-RE8CH-Custody-Service-Token") != "" {
						t.Error("custody credential forwarded to identity authority")
					}
					var body struct {
						Action string `json:"p_action"`
					}
					json.NewDecoder(r.Body).Decode(&body)
					if scenario == "identity-ineligible" {
						w.WriteHeader(403)
						fmt.Fprint(w, `{}`)
						return
					}
					switch body.Action {
					case "plan":
						if state == "cancelled" {
							state = "planned"
						}
					case "cancel":
						cancellations++
						state = "cancelled"
					case "revoke":
						state = "revoked"
					case "reserve":
						if state != "sealed" {
							state = "reserved"
						}
					case "complete":
						state = "sealed"
					case "fail":
						state = "failed"
					case "recovery":
						state = "recovery"
					}
					json.NewEncoder(w).Encode(receipt(state))
				case "/custody":
					want := ""
					if scenario == "independent" {
						want = "independent-v1"
					}
					if r.Header.Get("X-RE8CH-Enrollment-Receiver") != want {
						t.Error("wrong receiver")
					}
					if r.Header.Get("Authorization") != "Bearer human-admin" || r.Header.Get("X-RE8CH-Custody-Service-Token") != "custody-service-test" {
						t.Error("custody requires both actor and service identity")
					}
					var body struct {
						Action  string              `json:"action"`
						Session *v2TokenResponse    `json:"session"`
						Target  agentBootstrapInput `json:"target"`
					}
					json.NewDecoder(r.Body).Decode(&body)
					if scenario == "plan-correction" && body.Action == "plan" && body.Target.ProviderSandboxID == "wrong-preview" {
						w.WriteHeader(403)
						fmt.Fprint(w, `{}`)
						return
					}
					if body.Action == "revoke" {
						revokeAttempts++
						if scenario == "cleanup-retry" && revokeAttempts == 1 {
							w.WriteHeader(503)
							fmt.Fprint(w, `{}`)
							return
						}
					}
					if scenario == "custody-unavailable" {
						w.WriteHeader(503)
						fmt.Fprint(w, `{}`)
						return
					}
					output := receipt(map[string]string{"plan": "planned", "reserve": "reserved", "seal": "sealed", "revoke": "revoked"}[body.Action])
					if body.Action == "seal" {
						seals++
						if body.Session == nil || body.Session.AccessToken != bearer || body.Session.RefreshToken != refresh {
							t.Error("only normal agent session may seal")
						}
						if scenario == "seal-failure" || scenario == "cleanup-retry" {
							w.WriteHeader(503)
							fmt.Fprint(w, `{"access_token":"must-not-leak"}`)
							return
						}
						if scenario == "wrong-runtime-ack" {
							output.CustodyRef = "credential://agent-session/other"
						}
					}
					json.NewEncoder(w).Encode(output)
				case "/admin/generate_link":
					if r.Header.Get("Authorization") != "Bearer gotrue-service-test" {
						t.Error("GoTrue service identity required")
					}
					var payload map[string]string
					json.NewDecoder(r.Body).Decode(&payload)
					if payload["type"] != "magiclink" || payload["email"] != "aurora@example.com" || payload["password"] != "" {
						t.Error("one-time login must not set/read a password")
					}
					fmt.Fprint(w, `{"hashed_token":"synthetic-link-never-return","verification_type":"magiclink"}`)
				case "/verify":
					var payload map[string]string
					json.NewDecoder(r.Body).Decode(&payload)
					if payload["type"] != "magiclink" || payload["token_hash"] != "synthetic-link-never-return" {
						t.Error("normal GoTrue one-time verification required")
					}
					json.NewEncoder(w).Encode(v2TokenResponse{AccessToken: bearer, RefreshToken: refresh, ExpiresIn: 3600})
				case "/admin/users/" + subject:
					if scenario == "one-time-link" || scenario == "independent" {
						if r.Method != "GET" {
							t.Error("existing password must remain untouched")
						}
						fmt.Fprintf(w, `{"id":%q,"email":"aurora@example.com"}`, subject)
						return
					}
					if r.Method != "PUT" {
						t.Error("unexpected identity mutation")
					}
					if r.Header.Get("Authorization") != "Bearer gotrue-service-test" {
						t.Error("normal GoTrue admin API required")
					}
					passwordWrites++
					var body map[string]string
					json.NewDecoder(r.Body).Decode(&body)
					generated = body["password"]
					if len(generated) < 48 {
						t.Error("generated credential too short")
					}
					fmt.Fprint(w, `{}`)
				case "/token":
					if r.URL.Query().Get("grant_type") != "password" {
						t.Error("normal password login required")
					}
					var body map[string]string
					json.NewDecoder(r.Body).Decode(&body)
					if body["email"] != "aurora@example.com" || body["password"] != generated {
						t.Error("login target or secret mismatch")
					}
					json.NewEncoder(w).Encode(v2TokenResponse{AccessToken: bearer, RefreshToken: refresh, ExpiresIn: 3600})
				case "/rpc/select_active_organization":
					if r.Header.Get("Authorization") != "Bearer "+bearer {
						t.Error("organization selected using wrong identity")
					}
					fmt.Fprint(w, `{"tenantRef":"re8ch","active":true}`)
				case "/rpc/my_tenant_runtime_contexts":
					fmt.Fprint(w, `[{"tenant_ref":"re8ch","is_active":true}]`)
				case "/logout":
					logouts++
					if r.URL.Query().Get("scope") != "local" {
						t.Error("compensation must revoke only the new session")
					}
					if r.Header.Get("Authorization") != "Bearer "+bearer {
						t.Error("revoke only generated agent session")
					}
					w.WriteHeader(204)
				default:
					t.Errorf("unexpected route %s", r.URL.Path)
					w.WriteHeader(404)
				}
			}))
			defer authority.Close()
			oldAuth, oldRW := identityAuthURL, identityRWURL
			identityAuthURL, identityRWURL = authority.URL, authority.URL
			defer func() { identityAuthURL, identityRWURL = oldAuth, oldRW }()
			t.Setenv("AGENT_SESSION_CUSTODY_URL", authority.URL+"/custody")
			t.Setenv("AGENT_SESSION_CUSTODY_SERVICE_TOKEN", "custody-service-test")
			t.Setenv("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "gotrue-service-test")
			in := agentBootstrapInput{UserID: subject, ExpectedEmail: "aurora@example.com", OrganizationRef: "re8ch", RuntimeUID: runtime, ProviderSandboxID: "sandbox-existing", AgentManaged: true, Apply: true, PlanHash: hash, IdempotencyKey: "bootstrap-idempotency-0001"}
			if scenario == "plan-correction" {
				in.Apply = false
				in.ProviderSandboxID = "wrong-preview"
			}
			if scenario == "one-time-link" || scenario == "independent" {
				in.LoginMethod = "one-time-link"
			}
			raw, _ := json.Marshal(in)
			result := agentSessionBootstrap(&testEvent{method: "POST", body: raw, headers: map[string]string{"Authorization": "Bearer human-admin", "X-RE8CH-Enrollment-Receiver": "independent-v1"}}, scenario == "independent")
			for _, secret := range []string{bearer, refresh, "must-not-leak", "synthetic-link-never-return", generated} {
				if secret != "" && strings.Contains(string(result.Body), secret) {
					t.Fatal("secret leaked in response")
				}
			}
			switch scenario {
			case "plan-correction":
				if result.StatusCode != 503 || state != "cancelled" || cancellations != 1 || passwordWrites != 0 {
					t.Fatalf("failed preview pinned identity: status=%d state=%s", result.StatusCode, state)
				}
				in.ProviderSandboxID = "sandbox-existing"
				raw, _ = json.Marshal(in)
				result = v2AgentSessionBootstrap(&testEvent{method: "POST", body: raw, headers: map[string]string{"Authorization": "Bearer human-admin"}})
				if result.StatusCode != 200 || state != "planned" {
					t.Fatal("corrected preview rejected")
				}
				in.Apply = true
				raw, _ = json.Marshal(in)
				result = v2AgentSessionBootstrap(&testEvent{method: "POST", body: raw, headers: map[string]string{"Authorization": "Bearer human-admin"}})
				if result.StatusCode != 200 || state != "sealed" || passwordWrites != 1 {
					t.Fatalf("corrected target did not bootstrap: status=%d state=%s", result.StatusCode, state)
				}
			case "cleanup-retry":
				if result.StatusCode != 503 || state != "recovery" || passwordWrites != 1 || logouts != 1 {
					t.Fatalf("partial cleanup did not require recovery: status=%d state=%s", result.StatusCode, state)
				}
				in.Action = "revoke"
				in.Apply = false
				raw, _ = json.Marshal(in)
				result = v2AgentSessionBootstrap(&testEvent{method: "POST", body: raw, headers: map[string]string{"Authorization": "Bearer human-admin"}})
				if result.StatusCode != 200 || state != "revoked" || passwordWrites != 1 || seals != 1 || revokeAttempts != 2 {
					t.Fatalf("bounded cleanup retry failed: status=%d state=%s writes=%d", result.StatusCode, state, passwordWrites)
				}
			case "one-time-link", "independent":
				if result.StatusCode != 200 || passwordWrites != 0 || seals != 1 || state != "sealed" {
					t.Fatalf("one-time first session failed or reset password: status=%d writes=%d", result.StatusCode, passwordWrites)
				}
			case "success":
				if result.StatusCode != 200 || passwordWrites != 1 || seals != 1 || state != "sealed" || logouts != 0 {
					t.Fatalf("bootstrap did not finish: status=%d state=%s", result.StatusCode, state)
				}
			case "replay":
				if result.StatusCode != 200 || passwordWrites != 0 || seals != 0 {
					t.Fatal("replay initialized another password")
				}
			case "seal-failure", "wrong-session-user", "wrong-runtime-ack":
				if result.StatusCode != 503 || passwordWrites != 1 || logouts != 1 || state != "failed" {
					t.Fatalf("failed bootstrap not compensated status=%d logouts=%d state=%s", result.StatusCode, logouts, state)
				}
			default:
				if result.StatusCode < 400 || passwordWrites != 0 || seals != 0 {
					t.Fatal("unsafe target reached identity mutation")
				}
			}
		})
	}
}

func TestAgentCustodyRejectsInsecureAuthority(t *testing.T) {
	for _, endpoint := range []string{"http://custody.tenant-infrastructure.svc/internal", "https://user:secret@runtime.example/internal", "https://runtime.example/internal?token=secret", "https://runtime.example/internal#fragment"} {
		t.Setenv("AGENT_SESSION_CUSTODY_URL", endpoint)
		if _, err := agentCustodyURL(); err == nil {
			t.Fatal("unsafe custody authority accepted")
		}
	}
}
