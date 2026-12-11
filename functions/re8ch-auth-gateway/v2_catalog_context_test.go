package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestV2CatalogContextUsesIdentitySelectedOrganization(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer session" {
			t.Fatalf("missing forwarded bearer")
		}
		switch r.URL.Path {
		case "/auth/v1/user":
			json.NewEncoder(w).Encode(map[string]string{"id": "00000000-0000-0000-0000-000000000001"})
		case "/rest/v1/rpc/my_tenant_runtime_contexts":
			json.NewEncoder(w).Encode([]map[string]any{{"tenant_ref": "acme", "tenant_role": "admin", "is_active": true}})
		default:
			http.NotFound(w, r)
		}
	}))
	defer upstream.Close()
	oldAuth, oldRO := identityAuthURL, identityROURL
	identityAuthURL, identityROURL = upstream.URL+"/auth/v1", upstream.URL+"/rest/v1"
	defer func() { identityAuthURL, identityROURL = oldAuth, oldRO }()

	response := v2CatalogContext(&testEvent{method: "GET", headers: map[string]string{
		"Authorization": "Bearer session", "X-RE8CH-Tenant": "forged",
	}})
	if response.StatusCode != 200 || !json.Valid(response.Body) {
		t.Fatalf("unexpected response: %d %s", response.StatusCode, response.Body)
	}
	var body map[string]any
	json.Unmarshal(response.Body, &body)
	if body["activeTenantRef"] != "acme" {
		t.Fatalf("active tenant came from the request: %#v", body)
	}
}
