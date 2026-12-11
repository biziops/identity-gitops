package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestPlatformCompleteLinksWithValidAAL1Session(t *testing.T) {
	const userID = "11111111-1111-4111-8111-111111111111"
	linked := false
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/rpc/platform_identity_ticket_valid":
			_, _ = w.Write([]byte("true"))
		case "/user":
			_, _ = w.Write([]byte(`{"id":"` + userID + `"}`))
		case "/rpc/platform_identity_complete":
			linked = true
			_, _ = w.Write([]byte(`"` + userID + `"`))
		case "/admin/users/" + userID:
			w.WriteHeader(http.StatusServiceUnavailable)
		default:
			t.Errorf("unexpected path: %s", r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer server.Close()
	previousAuth, previousRW := identityAuthURL, identityRWURL
	identityAuthURL, identityRWURL = server.URL, server.URL
	defer func() { identityAuthURL, identityRWURL = previousAuth, previousRW }()
	t.Setenv("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "test-admin-key")
	resp := v2PlatformComplete(&testEvent{method: "POST", body: []byte(`{"action":"link","ticket":"` + strings.Repeat("a", 48) + `"}`), headers: map[string]string{"Authorization": "Bearer aal1-session"}})
	if !linked || resp.StatusCode != http.StatusServiceUnavailable {
		t.Fatalf("valid session did not reach identity link: linked=%t status=%d", linked, resp.StatusCode)
	}
}

func TestPlatformCompleteRejectsUnissuedTicketBeforeCreatingAccount(t *testing.T) {
	rpc := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/rpc/platform_identity_ticket_valid" {
			t.Errorf("unexpected RPC: %s", r.URL.Path)
		}
		_, _ = w.Write([]byte("false"))
	}))
	defer rpc.Close()
	previous := identityRWURL
	identityRWURL = rpc.URL
	defer func() { identityRWURL = previous }()
	resp := v2PlatformComplete(&testEvent{method: "POST", body: []byte(`{"action":"create","ticket":"` + strings.Repeat("a", 48) + `"}`)})
	if resp.StatusCode != 409 {
		t.Fatalf("status = %d", resp.StatusCode)
	}
}

func TestPlatformNativeEndpointRejectsBrowserOrigin(t *testing.T) {
	resp := v2PlatformCode(&testEvent{method: "POST", body: []byte(`{"provider":"wechat","code":"example-code"}`), headers: map[string]string{"Origin": "https://evil.example"}})
	if resp.StatusCode != 403 {
		t.Fatalf("status = %d", resp.StatusCode)
	}
}

func TestPlatformSessionRejectsDifferentGoTrueUser(t *testing.T) {
	const target = "11111111-1111-4111-8111-111111111111"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/admin/users/" + target:
			_, _ = w.Write([]byte(`{"id":"` + target + `","email":"alias@identity.re8ch.invalid"}`))
		case "/admin/generate_link":
			_, _ = w.Write([]byte(`{"hashed_token":"hash","verification_type":"magiclink"}`))
		case "/verify":
			_, _ = w.Write([]byte(`{"access_token":"token","refresh_token":"refresh","expires_in":3600}`))
		case "/user":
			_, _ = w.Write([]byte(`{"id":"22222222-2222-4222-8222-222222222222"}`))
		default:
			t.Errorf("unexpected path: %s", r.URL.Path)
		}
	}))
	defer server.Close()
	previous := identityAuthURL
	identityAuthURL = server.URL
	defer func() { identityAuthURL = previous }()
	t.Setenv("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "test-admin-key")
	if _, err := platformGoTrueSession(target); err == nil {
		t.Fatal("accepted session for a different GoTrue user")
	}
}
