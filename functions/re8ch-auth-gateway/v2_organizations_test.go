package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestOrganizationAPIKeepsROAndRWAndSessionScope(t *testing.T) {
	admin := true
	lastRPC := ""
	lastBase := ""
	upstream := func(base string) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			if r.Header.Get("Authorization") != "Bearer caller" {
				t.Error("caller identity not forwarded")
			}
			switch r.URL.Path {
			case "/user":
				_, _ = w.Write([]byte(`{"id":"user"}`))
			case "/rpc/platform_session_entitlement":
				_ = json.NewEncoder(w).Encode(map[string]any{"subject": "user", "sessionId": "login", "platformAdmin": admin})
			default:
				lastRPC = r.URL.Path
				lastBase = base
				_, _ = w.Write([]byte(`{"ok":true}`))
			}
		}
	}
	rw := httptest.NewServer(upstream("rw"))
	defer rw.Close()
	ro := httptest.NewServer(upstream("ro"))
	defer ro.Close()
	oldAuth, oldRW, oldRO := identityAuthURL, identityRWURL, identityROURL
	identityAuthURL, identityRWURL, identityROURL = rw.URL, rw.URL, ro.URL
	defer func() { identityAuthURL, identityRWURL, identityROURL = oldAuth, oldRW, oldRO }()
	cases := []struct{ method, path, body, rpc, base string }{
		{"GET", "/v2/organizations", "", "organization_directory", "ro"},
		{"GET", "/v2/organizations/acme", "", "platform_organization_get", "ro"},
		{"GET", "/v2/organizations/acme/members", "", "platform_organization_members", "ro"},
		{"POST", "/v2/organizations", `{"tenantRef":"new-org","displayName":"New"}`, "create_child_organization", "rw"},
		{"PATCH", "/v2/organizations/acme", `{"displayName":"Updated"}`, "rename_organization", "rw"},
		{"POST", "/v2/organizations/acme/members", `{"userId":"11111111-1111-1111-1111-111111111111","role":"member"}`, "set_organization_member", "rw"},
		{"PATCH", "/v2/organizations/acme/members/11111111-1111-1111-1111-111111111111", `{"role":"admin"}`, "set_organization_member", "rw"},
		{"DELETE", "/v2/organizations/acme/members/11111111-1111-1111-1111-111111111111", "", "remove_organization_member", "rw"},
	}
	for _, c := range cases {
		e := &testEvent{method: c.method, path: c.path, body: []byte(c.body), headers: map[string]string{"Authorization": "Bearer caller"}}
		result := v2Organizations(e, c.path)
		if result.StatusCode != 200 || lastRPC != "/rpc/"+c.rpc || lastBase != c.base {
			t.Fatalf("%s %s: %d %s %s", c.method, c.path, result.StatusCode, lastRPC, lastBase)
		}
	}
	admin = false
	lastRPC = ""
	result := v2Organizations(&testEvent{method: "GET", headers: map[string]string{"Authorization": "Bearer caller"}}, "/v2/organizations")
	if result.StatusCode != 403 || lastRPC != "" {
		t.Fatal("ordinary session reached organization RPC")
	}
	admin = true
	for _, path := range []string{"/v2/organizations/admin", "/v2/organizations/acme"} {
		lastRPC = ""
		result = v2Organizations(&testEvent{method: "DELETE", headers: map[string]string{"Authorization": "Bearer caller"}}, path)
		if result.StatusCode == 200 || lastRPC != "" {
			t.Fatal("unsafe organization archive accepted")
		}
	}
}
