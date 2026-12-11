package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestV2StartUsesPKCEAndRegisteredReturnOrigin(t *testing.T) {
	oldPublic, oldInternal := identityAuthURL, identityAuthInternalURL
	identityAuthURL = "https://public-issuer.example/auth/v1"
	identityAuthInternalURL = "http://supabase-identity-auth.supabase-identity.svc.cluster.local:9999"
	defer func() { identityAuthURL, identityAuthInternalURL = oldPublic, oldInternal }()

	bad := v2Start(&testEvent{method: "GET", url: "https://api.re8ch.com/auth/v2/start/google?return_to=https://evil.example/callback"}, "google")
	if bad.StatusCode != 400 {
		t.Fatalf("unregistered return status = %d", bad.StatusCode)
	}
	good := v2Start(&testEvent{method: "GET", url: "https://api.re8ch.com/auth/v2/start/google?return_to=https://auth.re8ch.com/account"}, "google")
	if good.StatusCode != 302 {
		t.Fatalf("start status = %d", good.StatusCode)
	}
	location := good.Headers["Location"].(string)
	u, err := url.Parse(location)
	if err != nil || u.Scheme+"://"+u.Host+u.Path != identityAuthURL+"/authorize" ||
		u.Query().Get("provider") != "google" || u.Query().Get("code_challenge_method") != "s256" ||
		u.Query().Get("redirect_to") != "https://api.re8ch.com/auth/v2/callback" {
		t.Fatalf("unexpected GoTrue authorization URL: %s", location)
	}
	if good.Headers["Set-Cookie"] == "" {
		t.Fatal("missing PKCE state cookie")
	}
}

func TestV2CallbackExchangesCodeAndStoresGoTrueSession(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/token":
			if r.URL.Query().Get("grant_type") != "pkce" {
				t.Errorf("grant = %s", r.URL.RawQuery)
			}
			var body map[string]string
			_ = json.NewDecoder(r.Body).Decode(&body)
			if body["auth_code"] != "code-1" || body["code_verifier"] != "verifier-1" {
				t.Errorf("unexpected code exchange")
			}
			_, _ = w.Write([]byte(`{"access_token":"gotrue-access","refresh_token":"gotrue-refresh","expires_in":3600}`))
		case "/user":
			if r.Header.Get("Authorization") != "Bearer gotrue-access" {
				t.Errorf("unexpected user authorization")
			}
			_, _ = w.Write([]byte(`{"id":"46c34c5f-3efe-4a04-8c26-67b0737da1c1"}`))
		default:
			t.Errorf("unexpected path: %s", r.URL.Path)
		}
	}))
	defer server.Close()
	oldPublic, oldInternal := identityAuthURL, identityAuthInternalURL
	identityAuthURL = "https://public-issuer.example/auth/v1"
	identityAuthInternalURL = server.URL
	defer func() { identityAuthURL, identityAuthInternalURL = oldPublic, oldInternal }()
	state := v2LoginState{Verifier: "verifier-1", ReturnTo: "https://auth.re8ch.com/account", Provider: "google", ExpiresAt: time.Now().Add(time.Minute)}
	resp := v2Callback(&testEvent{method: "GET", url: "https://api.re8ch.com/auth/v2/callback?code=code-1", headers: map[string]string{
		"Cookie": v2StateName + "=" + encodeSigned(state),
	}})
	if resp.StatusCode != 302 || resp.Headers["Location"] != state.ReturnTo {
		t.Fatalf("callback response: %d %v", resp.StatusCode, resp.Headers)
	}
	cookies, ok := resp.Headers["Set-Cookie"].([]string)
	if !ok || len(cookies) != 3 || !strings.Contains(strings.Join(cookies, " "), "re8ch_v2_access=gotrue-access") {
		t.Fatalf("session cookies missing: %v", resp.Headers["Set-Cookie"])
	}
}
