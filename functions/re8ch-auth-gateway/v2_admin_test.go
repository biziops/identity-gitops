package main

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestPlatformSessionUsesVerifiedSubjectAndSharedDecision(t *testing.T) {
	auth := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer user-token" {
			w.WriteHeader(401)
			return
		}
		_, _ = w.Write([]byte(`{"id":"user-1"}`))
	}))
	defer auth.Close()
	subject := "user-1"
	admin := true
	rw := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" || r.URL.Path != "/rpc/platform_session_entitlement" || r.Header.Get("Authorization") != "Bearer user-token" {
			t.Errorf("incorrect entitlement request")
			w.WriteHeader(400)
			return
		}
		if admin {
			_, _ = w.Write([]byte(`{"subject":"` + subject + `","sessionId":"login-1","platformAdmin":true}`))
		} else {
			_, _ = w.Write([]byte(`{"subject":"` + subject + `","sessionId":"login-1","platformAdmin":false}`))
		}
	}))
	defer rw.Close()
	oldAuth, oldRW := identityAuthURL, identityRWURL
	identityAuthURL, identityRWURL = "http://public-auth-must-not-be-called.invalid", rw.URL
	t.Setenv("IDENTITY_USER_URL", auth.URL+"/user")
	defer func() { identityAuthURL, identityRWURL = oldAuth, oldRW }()
	event := &testEvent{method: "GET", path: "/auth/v2/platform/session", headers: map[string]string{"Authorization": "Bearer user-token"}}
	response := v2PlatformSession(event)
	if response.StatusCode != 200 || bodyMap(t, response)["platformAdmin"] != true {
		t.Fatalf("admin grant lost: %v", response)
	}
	admin = false
	response = v2PlatformSession(event)
	if response.StatusCode != 200 || bodyMap(t, response)["platformAdmin"] != false {
		t.Fatal("non-admin grant not preserved")
	}
	subject = "other-user"
	response = v2PlatformSession(event)
	if response.StatusCode != 503 {
		t.Fatal("cross-user grant accepted")
	}
	response = v2PlatformSession(&testEvent{headers: map[string]string{"Cookie": "re8ch_sso=legacy"}})
	if response.StatusCode != 401 {
		t.Fatal("legacy session accepted")
	}
}

func TestPlatformSessionRejectsAmbientV2Cookie(t *testing.T) {
	response := v2PlatformSession(&testEvent{headers: map[string]string{"Cookie": v2AccessName + "=valid-but-ambient"}})
	if response.StatusCode != 401 {
		t.Fatal("platform authorization accepted ambient cookie")
	}
}

func TestPlatformSessionDistinguishesIdentityFailureFromInvalidToken(t *testing.T) {
	for _, tc := range []struct {
		name   string
		status int
		body   string
		want   int
	}{
		{"invalid token", 401, `{}`, 401},
		{"forbidden", 403, `{}`, 401},
		{"backend failure", 500, `{}`, 503},
		{"bad gateway", 502, `{}`, 503},
		{"malformed response", 200, `not json`, 503},
		{"missing identity", 200, `{}`, 503},
	} {
		t.Run(tc.name, func(t *testing.T) {
			upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.WriteHeader(tc.status)
				_, _ = w.Write([]byte(tc.body))
			}))
			defer upstream.Close()
			t.Setenv("IDENTITY_USER_URL", upstream.URL)
			response := v2PlatformSession(&testEvent{headers: map[string]string{"Authorization": "Bearer test"}})
			if response.StatusCode != tc.want {
				t.Fatalf("got %d, want %d", response.StatusCode, tc.want)
			}
		})
	}
	t.Run("transport failure", func(t *testing.T) {
		upstream := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
		upstream.Close()
		t.Setenv("IDENTITY_USER_URL", upstream.URL)
		response := v2PlatformSession(&testEvent{headers: map[string]string{"Authorization": "Bearer test"}})
		if response.StatusCode != 503 {
			t.Fatalf("transport failure misclassified: %d", response.StatusCode)
		}
	})
}
