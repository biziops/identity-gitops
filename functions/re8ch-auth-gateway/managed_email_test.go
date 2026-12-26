package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
)

func TestManagedMailboxAssignment(t *testing.T) {
	const actor = "11111111-1111-4111-8111-111111111111"
	const uid = "22222222-2222-4222-8222-222222222222"
	const email = "allocated@example.invalid"
	const valid = `{"expectedEmail":"allocated@example.invalid","mailboxRef":"account-ref"}`
	for _, tc := range []struct {
		name, token, target, body, existing string
		code, writes                        int
	}{
		{"new", "admin", uid, valid, "", 200, 1},
		{"confirmed", "admin", uid, valid, email, 200, 0},
		{"pending", "admin", uid, valid, email, 200, 1},
		{"ordinary", "member", uid, valid, "", 403, 0},
		{"self", "admin", actor, valid, "", 403, 0},
		{"missing", "admin", uid, `{"expectedEmail":"allocated@example.invalid"}`, "", 400, 0},
		{"invalid", "admin", uid, `{"expectedEmail":"unknown","mailboxRef":"a"}`, "", 400, 0},
		{"outside", "admin", uid, `{"expectedEmail":"x@other.invalid","mailboxRef":"a"}`, "", 403, 0},
		{"override", "admin", uid, `{"expectedEmail":"allocated@example.invalid","mailboxRef":"a","verified":true}`, "", 400, 0},
		{"different", "admin", uid, valid, "different@example.invalid", 409, 0},
		{"deleted", "admin", uid, valid, "", 404, 0},
		{"claimed", "admin", uid, valid, "", 409, 1},
		{"drift", "admin", uid, valid, "", 503, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var writes atomic.Int32
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "application/json")
				switch r.URL.Path {
				case "/user":
					json.NewEncoder(w).Encode(map[string]any{"id": actor})
				case "/rpc/platform_session_entitlement":
					json.NewEncoder(w).Encode(map[string]any{"subject": actor, "sessionId": "session", "platformAdmin": r.Header.Get("Authorization") == "Bearer admin"})
				case "/admin/users/" + uid:
					if r.Header.Get("Authorization") != "Bearer test-key" {
						t.Error("incorrect internal auth")
					}
					if r.Method == "PUT" {
						writes.Add(1)
						var patch map[string]any
						if json.NewDecoder(r.Body).Decode(&patch) != nil || patch["email_confirm"] != true || tc.existing == "" && (patch["email"] != email || len(patch) != 2) || tc.existing != "" && len(patch) != 1 {
							t.Error("invalid update")
						}
						if tc.name == "claimed" {
							w.WriteHeader(422)
							fmt.Fprint(w, `{"error_code":"email_exists"}`)
							return
						}
					}
					u := map[string]any{"id": uid, "email": tc.existing}
					if tc.name == "deleted" {
						u["deleted_at"] = "deleted"
					}
					if tc.name == "confirmed" || writes.Load() > 0 {
						u["email"] = email
						u["email_confirmed_at"] = "confirmed"
					}
					if tc.name == "drift" && writes.Load() > 0 {
						u["email"] = "other@example.invalid"
					}
					json.NewEncoder(w).Encode(u)
				default:
					t.Error("unexpected endpoint")
				}
			}))
			defer srv.Close()
			oldAuth, oldRW, oldInternal := identityAuthURL, identityRWURL, identityAuthInternalURL
			defer func() { identityAuthURL, identityRWURL, identityAuthInternalURL = oldAuth, oldRW, oldInternal }()
			identityAuthURL, identityRWURL, identityAuthInternalURL = srv.URL, srv.URL, ""
			t.Setenv("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "test-key")
			t.Setenv("IDENTITY_MANAGED_EMAIL_DOMAIN", "example.invalid")
			path := "/v2/users/" + tc.target + "/bind-managed-email"
			event := &testEvent{method: "POST", path: path, body: []byte(tc.body), headers: map[string]string{"Authorization": "Bearer " + tc.token}}
			resp := v2Users(event, path)
			if resp.StatusCode != tc.code || int(writes.Load()) != tc.writes {
				t.Fatalf("HTTP %d, writes %d", resp.StatusCode, writes.Load())
			}
			if tc.code == 200 {
				var d map[string]any
				if json.Unmarshal(resp.Body, &d) != nil || len(d) != 5 || d["verified"] != true || d["userId"] != uid || d["email"] != email || d["mailboxRef"] != "account-ref" || d["bound"] != true {
					t.Error("invalid receipt")
				}
			}
		})
	}
}

func TestManagedMailboxUnsupportedMethods(t *testing.T) {
	const path = "/v2/users/22222222-2222-4222-8222-222222222222/bind-managed-email"
	for _, method := range []string{http.MethodTrace, http.MethodGet, http.MethodPut, http.MethodPatch, http.MethodDelete, http.MethodHead} {
		resp := bindManagedUserEmail(&testEvent{method: method, path: path}, path, "11111111-1111-4111-8111-111111111111", "")
		if resp.StatusCode != http.StatusMethodNotAllowed || resp.Headers["Allow"] != "POST, OPTIONS" {
			t.Errorf("%s returned %d with Allow %v", method, resp.StatusCode, resp.Headers["Allow"])
		}
	}
}
