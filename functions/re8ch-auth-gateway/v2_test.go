package main

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

func TestV2MeDelegatesToGoTrueAndReadOnlyProjection(t *testing.T) {
	authServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/user" || r.Header.Get("Authorization") != "Bearer gotrue-token" {
			t.Errorf("unexpected GoTrue request: %s %s", r.URL.Path, r.Header.Get("Authorization"))
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"id":"46c34c5f-3efe-4a04-8c26-67b0737da1c1","email":"harry@re8ch.com","user_metadata":{"name":"Harry"}}`))
	}))
	defer authServer.Close()
	roServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer gotrue-token" {
			t.Errorf("unexpected read-only authorization: %s", r.URL.Path)
		}
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/rpc/my_organizations":
			_, _ = w.Write([]byte(`[{"tenant_ref":"re8ch","display_name":"RE8CH","role":"admin"}]`))
		case "/rpc/my_profile":
			_, _ = w.Write([]byte(`{"username":"harryneo","displayName":"Harry","contactEmail":"harry@re8ch.com"}`))
		default:
			t.Errorf("unexpected read-only request: %s", r.URL.Path)
		}

	}))
	defer roServer.Close()
	oldAuth, oldRO := identityAuthURL, identityROURL
	identityAuthURL, identityROURL = authServer.URL, roServer.URL
	defer func() { identityAuthURL, identityROURL = oldAuth, oldRO }()

	response := v2Me(&testEvent{method: "GET", path: "/auth/v2/me", headers: map[string]string{"Authorization": "Bearer gotrue-token"}})
	if response.StatusCode != 200 {
		t.Fatalf("status = %d, body = %s", response.StatusCode, response.Body)
	}
	identity := bodyMap(t, response)["identity"].(map[string]any)
	if identity["subject"] != "46c34c5f-3efe-4a04-8c26-67b0737da1c1" {
		t.Fatalf("unexpected identity: %v", identity)
	}
	if identity["organizations"].([]any)[0].(map[string]any)["tenantRef"] != "re8ch" {
		t.Fatalf("unexpected organizations: %v", identity["organizations"])
	}
}

func TestV2MeRejectsLegacyCookie(t *testing.T) {
	response := v2Me(&testEvent{method: "GET", path: "/auth/v2/me", headers: map[string]string{"Cookie": "re8ch_sso=legacy"}})
	if response.StatusCode != 401 {
		t.Fatalf("status = %d", response.StatusCode)
	}
}

type identityValidationTransport func(*http.Request) (*http.Response, error)

func (f identityValidationTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	return f(r)
}

// The same GoTrue validation result must have the same meaning for identity
// identity context consumers. Infrastructure failures must not tell clients to
// discard a valid session or continue to product projections.
func TestIdentityContextValidationFailures(t *testing.T) {
	oldClient, oldAuth, oldInternal := httpClient, identityAuthURL, identityAuthInternalURL
	t.Cleanup(func() {
		httpClient, identityAuthURL, identityAuthInternalURL = oldClient, oldAuth, oldInternal
	})
	identityAuthURL, identityAuthInternalURL = "https://identity.example.test/auth/v1", ""
	t.Setenv("IDENTITY_USER_URL", identityAuthURL+"/user")

	for _, tc := range []struct {
		name       string
		status     int
		body       string
		err        error
		wantStatus int
		wantCode   string
	}{
		{name: "unauthorized", status: 401, wantStatus: 401, wantCode: "unauthorized"},
		{name: "forbidden_session", status: 403, wantStatus: 401, wantCode: "unauthorized"},
		{name: "rate_limited", status: 429, wantStatus: 503, wantCode: "identity_unavailable"},
		{name: "upstream_500", status: 500, wantStatus: 503, wantCode: "identity_unavailable"},
		{name: "upstream_503", status: 503, wantStatus: 503, wantCode: "identity_unavailable"},
		{name: "timeout", err: context.DeadlineExceeded, wantStatus: 503, wantCode: "identity_unavailable"},
		{name: "canceled", err: context.Canceled, wantStatus: 503, wantCode: "identity_unavailable"},
		{name: "network", err: errors.New("connection refused"), wantStatus: 503, wantCode: "identity_unavailable"},
		{name: "malformed_json", status: 200, body: `{`, wantStatus: 503, wantCode: "identity_unavailable"},
		{name: "missing_subject", status: 200, body: `{}`, wantStatus: 503, wantCode: "identity_unavailable"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			for _, entry := range []struct {
				name    string
				handler func(nuclio.Event) nuclio.Response
			}{{"me", v2Me}, {"catalog_context", v2CatalogContext}, {"platform_session", v2PlatformSession}, {"avatar_upload", v2AvatarUpload}} {
				t.Run(entry.name, func(t *testing.T) {
					calls := 0
					httpClient = &http.Client{Transport: identityValidationTransport(func(r *http.Request) (*http.Response, error) {
						calls++
						if r.URL.String() != identityAuthURL+"/user" || r.Header.Get("Authorization") != "Bearer session" {
							t.Fatalf("unexpected upstream request: %s", r.URL)
						}
						if tc.err != nil {
							return nil, tc.err
						}
						return &http.Response{StatusCode: tc.status, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(tc.body))}, nil
					})}
					response := entry.handler(&testEvent{method: "GET", headers: map[string]string{"Authorization": "Bearer session"}})
					if response.StatusCode != tc.wantStatus {
						t.Fatalf("status = %d, want %d; body = %s", response.StatusCode, tc.wantStatus, response.Body)
					}
					if got := bodyMap(t, response)["error"].(map[string]any)["code"]; got != tc.wantCode {
						t.Fatalf("error code = %v, want %s", got, tc.wantCode)
					}
					if calls != 1 {
						t.Fatalf("upstream requests = %d, want only identity validation", calls)
					}
				})
			}
		})
	}
}
