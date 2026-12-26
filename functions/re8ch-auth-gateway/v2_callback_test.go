package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestLegacyCallbackSelectionUsesSignedMatchingState(t *testing.T) {
	state := oauthState{State: "old-state", Provider: "google", ExpiresAt: time.Now().Add(time.Minute)}
	event := &testEvent{method: "GET", path: "/auth/callback/google", url: "https://api.re8ch.com/auth/callback/google?state=old-state", headers: map[string]string{
		"Cookie": stateCookieName + "=" + encodeSigned(state),
	}}
	if !legacyCallbackMatches(event, "google") {
		t.Fatal("matching legacy state was not recognized")
	}
	event.url = "https://api.re8ch.com/auth/callback/google?state=gotrue-state"
	if legacyCallbackMatches(event, "google") {
		t.Fatal("GoTrue state must not enter the legacy handler")
	}
}

func TestGoTrueCallbackProxyPreservesProviderRedirect(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" || r.URL.Path != "/callback" || !strings.Contains(r.URL.RawQuery, "state=state-1") {
			t.Errorf("unexpected callback request: %s %s", r.Method, r.URL.String())
		}
		if r.Header.Get("Content-Type") != "application/x-www-form-urlencoded" {
			t.Errorf("unexpected content type: %s", r.Header.Get("Content-Type"))
		}
		w.Header().Set("Location", "https://api.re8ch.com/auth/v2/callback?code=code-1")
		w.WriteHeader(http.StatusFound)
	}))
	defer server.Close()
	oldPublic, oldInternal := identityAuthURL, identityAuthInternalURL
	identityAuthURL = "https://public-issuer.example/auth/v1"
	identityAuthInternalURL = server.URL
	defer func() { identityAuthURL, identityAuthInternalURL = oldPublic, oldInternal }()
	response := proxyGoTrueCallback(&testEvent{method: "POST", url: "https://api.re8ch.com/auth/callback/apple?state=state-1", body: []byte("code=upstream-code&state=state-1")})
	if response.StatusCode != http.StatusFound {
		t.Fatalf("status = %d", response.StatusCode)
	}
	if response.Headers["Location"] != "https://api.re8ch.com/auth/v2/callback?code=code-1" {
		t.Fatalf("redirect = %v", response.Headers["Location"])
	}
}
