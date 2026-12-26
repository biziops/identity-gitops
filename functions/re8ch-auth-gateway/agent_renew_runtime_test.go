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

func TestAgentRenewOwnerLifecycleAndFailureBoundaries(t *testing.T) {
	for _, scenario := range []string{"success", "wrong-owner", "not-admin", "runtime-changed", "wrong-user", "reseal-failure", "cancel-failure", "metadata-recovery", "lost-reseal-response", "replay", "wrong-prior-revision", "organization-changed"} {
		t.Run(scenario, func(t *testing.T) {
			const actor = "11111111-1111-1111-1111-111111111111"
			const subject = "22222222-2222-2222-2222-222222222222"
			const runtime = "33333333-3333-3333-3333-333333333333"
			const access = "synthetic-renew-access-never-return"
			const refresh = "synthetic-renew-refresh-never-return"
			const otp = "synthetic-hashed-link-never-return"
			const hash = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
			expiry := time.Now().Add(30 * time.Minute).UTC().Format(time.RFC3339)
			oldExpiry := time.Now().Add(-time.Minute).UTC().Format(time.RFC3339)
			prior := agentBootstrapReceipt{State: "current", PlanHash: strings.Repeat("a", 64), CustodyRef: "credential://agent-session/" + runtime, ExpiresAt: oldExpiry}
			planned := agentBootstrapReceipt{State: "planned", PlanHash: hash, CustodyRef: prior.CustodyRef, ExpiresAt: expiry, Revision: "17", PreviousRevision: "17", PreviousPlanHash: prior.PlanHash, PreviousExpiresAt: oldExpiry}
			state := "current"
			custodySealed := false
			generations, logouts, completions := 0, 0, 0
			cancelled := false
			if scenario == "replay" {
				state = "sealed"
			}
			authority := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "application/json")
				switch r.URL.Path {
				case "/user":
					id := actor
					if r.Header.Get("Authorization") == "Bearer "+access {
						id = subject
						if scenario == "wrong-user" {
							id = actor
						}
					}
					fmt.Fprintf(w, `{"id":%q,"email":"aurora@example.com"}`, id)
				case "/rpc/platform_session_entitlement":
					json.NewEncoder(w).Encode(map[string]any{"subject": actor, "sessionId": "human-session", "platformAdmin": scenario != "not-admin"})
				case "/rpc/platform_agent_session_renew":
					if r.Header.Get("Authorization") != "Bearer human-admin" {
						t.Error("renew RPC lost human owner")
					}
					var body struct {
						Action  string                `json:"p_action"`
						Receipt agentBootstrapReceipt `json:"p_receipt"`
					}
					json.NewDecoder(r.Body).Decode(&body)
					if scenario == "wrong-owner" {
						w.WriteHeader(403)
						return
					}
					switch body.Action {
					case "plan":
						planned = body.Receipt
						state = "planned"
					case "reserve":
						state = "reserved"
					case "complete":
						completions++
						if scenario == "metadata-recovery" && completions == 1 {
							w.WriteHeader(503)
							return
						}
						state = "sealed"
						planned = body.Receipt
					case "fail":
						state = "failed"
					case "recovery":
						state = "recovery"
					}
					result := planned
					result.State = state
					if state == "current" {
						result = prior
					}
					json.NewEncoder(w).Encode(result)
				case "/custody":
					if r.Header.Get("Authorization") != "Bearer human-admin" || r.Header.Get("X-RE8CH-Custody-Service-Token") != "custody-service-test" {
						t.Error("custody missing owner/service identities")
					}
					var body struct {
						Action  string                `json:"action"`
						Receipt agentBootstrapReceipt `json:"receipt"`
						Session *v2TokenResponse      `json:"session"`
					}
					json.NewDecoder(r.Body).Decode(&body)
					result := planned
					switch body.Action {
					case "renew-plan":
						result.State = "planned"
					case "renew-reserve":
						if scenario == "runtime-changed" {
							w.WriteHeader(409)
							return
						}
						result.State = "reserved"
						result.Revision = "18"
					case "reseal":
						if body.Session == nil || body.Session.AccessToken != access {
							t.Error("normal user session missing")
						}
						if scenario == "reseal-failure" || scenario == "cancel-failure" {
							w.WriteHeader(503)
							return
						}
						custodySealed = true
						if scenario == "lost-reseal-response" {
							w.WriteHeader(503)
							return
						}
						result.State = "sealed"
						result.Revision = "20"
						if scenario == "wrong-prior-revision" {
							result.PreviousRevision = "wrong"
						}
					case "renew-cancel":
						if scenario == "cancel-failure" || custodySealed {
							w.WriteHeader(503)
							return
						}
						cancelled = true
						result.State = "cancelled"
						result.Revision = "21"
					case "renew-status":
						result.State = "reserved"
						if custodySealed {
							result.State = "sealed"
							result.Revision = "20"
						}
					default:
						t.Errorf("unknown renewal action %s", body.Action)
						w.WriteHeader(400)
						return
					}
					json.NewEncoder(w).Encode(result)
				case "/admin/users/" + subject:
					if r.Method != "GET" {
						t.Error("renew wrote auth user")
						w.WriteHeader(400)
						return
					}
					fmt.Fprintf(w, `{"id":%q,"email":"aurora@example.com"}`, subject)
				case "/admin/generate_link":
					var payload map[string]string
					json.NewDecoder(r.Body).Decode(&payload)
					if payload["type"] != "magiclink" || payload["email"] != "aurora@example.com" {
						t.Error("non-normal GoTrue operation")
					}
					generations++
					fmt.Fprintf(w, `{"hashed_token":%q,"verification_type":"magiclink"}`, otp)
				case "/verify":
					var payload map[string]string
					json.NewDecoder(r.Body).Decode(&payload)
					if payload["type"] != "magiclink" || payload["token_hash"] != otp {
						t.Error("link exchange mismatch")
					}
					json.NewEncoder(w).Encode(v2TokenResponse{AccessToken: access, RefreshToken: refresh, ExpiresIn: 1800})
				case "/logout":
					if !cancelled {
						t.Error("new session revoked before old custody restored")
					}
					logouts++
					fmt.Fprint(w, `{}`)
				case "/rpc/select_active_organization":
					fmt.Fprint(w, `{"tenantRef":"re8ch","active":true}`)
				case "/rpc/my_tenant_runtime_contexts":
					if scenario == "organization-changed" {
						fmt.Fprint(w, `[{"tenant_ref":"other","is_active":true}]`)
					} else {
						fmt.Fprint(w, `[{"tenant_ref":"re8ch","is_active":true}]`)
					}
				default:
					t.Errorf("unexpected renewal authority %s", r.URL.Path)
					w.WriteHeader(404)
				}
			}))
			defer authority.Close()
			oldRW, oldClient, oldAuth := identityRWURL, httpClient, identityAuthURL
			identityRWURL = authority.URL
			identityAuthURL = authority.URL
			httpClient = authority.Client()
			defer func() { identityRWURL = oldRW; httpClient = oldClient; identityAuthURL = oldAuth }()
			t.Setenv("IDENTITY_AUTH_BACKEND", authority.URL)
			t.Setenv("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "synthetic-service-role")
			t.Setenv("AGENT_SESSION_CUSTODY_URL", authority.URL+"/custody")
			t.Setenv("AGENT_SESSION_CUSTODY_SERVICE_TOKEN", "custody-service-test")
			input := agentBootstrapInput{Action: "renew", UserID: subject, ExpectedEmail: "aurora@example.com", OrganizationRef: "re8ch", RuntimeUID: runtime, ProviderSandboxID: "exact-existing", AgentManaged: true, IdempotencyKey: "renew-owned-agent-0001"}
			call := func(apply bool) int {
				input.Apply = apply
				if apply {
					input.PlanHash = hash
				}
				raw, _ := json.Marshal(input)
				response := v2AgentSessionBootstrap(&testEvent{method: "POST", body: raw, headers: map[string]string{"Authorization": "Bearer human-admin"}})
				for _, secret := range []string{access, refresh, otp, "synthetic-service-role"} {
					if strings.Contains(string(response.Body), secret) {
						t.Fatal("renew response exposed session material")
					}
				}
				return response.StatusCode
			}
			preview := call(false)
			if scenario == "wrong-owner" || scenario == "not-admin" {
				if preview < 400 || generations != 0 {
					t.Fatal("unauthorized renewal reached GoTrue")
				}
				return
			}
			if preview != 200 {
				t.Fatal("preview failed", preview)
			}
			if scenario == "replay" {
				if call(true) != 200 || generations != 0 {
					t.Fatal("sealed replay minted again")
				}
				return
			}
			result := call(true)
			if scenario == "lost-reseal-response" || scenario == "wrong-prior-revision" {
				if result != 503 || logouts != 0 || !custodySealed || state != "recovery" {
					t.Fatal("uncertain reseal destroyed current session", result, logouts, state)
				}
				if call(true) != 200 || generations != 1 {
					t.Fatal("sealed recovery did not complete metadata-only")
				}
				return
			}
			if scenario == "metadata-recovery" {
				if result != 503 || logouts != 0 || !custodySealed {
					t.Fatal("metadata outage destroyed resealed session")
				}
				if call(true) != 200 || generations != 1 {
					t.Fatal("metadata retry minted again")
				}
				return
			}
			if scenario == "success" {
				if result != 200 || generations != 1 || logouts != 0 {
					t.Fatal("normal renewal failed", result)
				}
				if call(true) != 200 || generations != 1 {
					t.Fatal("renew replay minted again")
				}
				return
			}
			if result < 400 {
				t.Fatal("unsafe renewal accepted", scenario)
			}
			if scenario == "runtime-changed" {
				if generations != 0 {
					t.Fatal("CAS conflict reached GoTrue")
				}
			} else if scenario == "cancel-failure" {
				if logouts != 0 {
					t.Fatal("uncertain custody candidate blindly revoked")
				}
			} else if !cancelled || logouts != 1 {
				t.Fatal("failed candidate not compensated", cancelled, logouts)
			}
		})
	}
}

func TestAgentRenewReceiptTimeUsesPostgresPrecision(t *testing.T) {
	if !sameAgentReceiptTime("2026-12-01T07:11:35.123456Z", "2026-12-01T07:11:35.123456+00:00") || !sameAgentReceiptTime("2026-12-01T07:11:35.123456789Z", "2026-12-01T07:11:35.123457Z") {
		t.Fatal("equivalent database timestamp rejected")
	}
	if sameAgentReceiptTime("2026-12-01T07:11:35Z", "2026-12-01T07:11:36Z") || sameAgentReceiptTime("invalid", "invalid") {
		t.Fatal("different custody expiry accepted")
	}
}
