package main

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestV2SessionHandoffRequiresTrustedOriginAndCurrentCookie(t *testing.T) {
	authServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/user" || r.Header.Get("Authorization") != "Bearer valid-access" {
			t.Errorf("unexpected identity check: %s", r.URL.Path)
		}
		_, _ = w.Write([]byte(`{"id":"46c34c5f-3efe-4a04-8c26-67b0737da1c1"}`))
	}))
	defer authServer.Close()
	previous := identityAuthURL
	identityAuthURL = authServer.URL
	defer func() { identityAuthURL = previous }()

	cookies := v2AccessName + "=valid-access; " + v2RefreshName + "=valid-refresh"
	denied := v2SessionHandoff(&testEvent{method: "POST", headers: map[string]string{"Origin": "https://evil.example", "Cookie": cookies}})
	if denied.StatusCode != 403 {
		t.Fatalf("untrusted origin status = %d", denied.StatusCode)
	}
	missing := v2SessionHandoff(&testEvent{method: "POST", headers: map[string]string{"Origin": "https://auth.re8ch.com"}})
	if missing.StatusCode != 401 {
		t.Fatalf("missing cookie status = %d", missing.StatusCode)
	}
	accepted := v2SessionHandoff(&testEvent{method: "POST", headers: map[string]string{"Origin": "https://auth.re8ch.com", "Cookie": cookies}})
	if accepted.StatusCode != 200 {
		t.Fatalf("valid session status = %d", accepted.StatusCode)
	}
	body := bodyMap(t, accepted)
	if body["access_token"] != "valid-access" || body["refresh_token"] != "valid-refresh" {
		t.Fatal("wrong session handoff")
	}
	if accepted.Headers["Access-Control-Allow-Origin"] != "https://auth.re8ch.com" {
		t.Fatal("handoff origin is not restricted")
	}
}
