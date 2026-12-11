package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestPrivacyTransport(t *testing.T) {
	oldRO, oldRW := identityROURL, identityRWURL
	defer func() { identityROURL, identityRWURL = oldRO, oldRW }()
	reads, writes := 0, 0
	handler := func(counter *int) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			*counter++
			if r.Header.Get("Authorization") != "Bearer caller" {
				t.Error("caller bearer missing")
			}
			if r.Header.Get("Cookie") != "" {
				t.Error("cookie forwarded")
			}
			w.Header().Set("Content-Type", "application/json")
			io.WriteString(w, `{"ok":true}`)
		}
	}
	ro := httptest.NewServer(handler(&reads))
	defer ro.Close()
	rw := httptest.NewServer(handler(&writes))
	defer rw.Close()
	identityROURL, identityRWURL = ro.URL, rw.URL
	call := func(method, name, body, auth string) int {
		event := &testEvent{method: method, url: "http://local/v2/privacy/" + name, body: []byte(body), headers: map[string]string{"Authorization": auth, "Content-Type": "application/json", "Cookie": "re8ch_v2_access=not-a-bearer"}}
		result := v2Privacy(event, "/v2/privacy/"+name)
		if result.Headers["Cache-Control"] != "no-store" {
			t.Error("private response cacheable")
		}
		if result.StatusCode == 405 && result.Headers["Allow"] != "POST, OPTIONS" {
			t.Error("missing Allow")
		}
		return result.StatusCode
	}
	for _, name := range []string{"my_identity_export", "my_account_requests", "admin_account_requests"} {
		if call("POST", name, "{}", "Bearer caller") != 200 {
			t.Fatal(name)
		}
	}
	if call("POST", "request_account_action", `{"p_request_type":"delete"}`, "Bearer caller") != 200 {
		t.Fatal("write")
	}
	if reads != 3 || writes != 1 {
		t.Fatalf("wrong authority: ro=%d rw=%d", reads, writes)
	}
	for _, body := range []string{`null`, `[]`, `{} {}`, `{"extra":true}`} {
		if call("POST", "my_identity_export", body, "Bearer caller") != 400 {
			t.Fatalf("bad body accepted: %s", body)
		}
	}
	if call("POST", "my_identity_export", "{}", "") != 401 {
		t.Fatal("cookie fallback")
	}
	if call("TRACE", "my_identity_export", "{}", "Bearer caller") != 405 {
		t.Fatal("method")
	}
	if call("POST", "private_admin_rpc", "{}", "Bearer caller") != 404 {
		t.Fatal("unlisted RPC")
	}
	if reads != 3 || writes != 1 {
		t.Fatal("invalid input reached database")
	}
}

func TestPrivacyNeverFollowsRedirect(t *testing.T) {
	old := identityROURL
	defer func() { identityROURL = old }()
	leaked := false
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { leaked = true }))
	defer target.Close()
	source := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { http.Redirect(w, r, target.URL, 302) }))
	defer source.Close()
	identityROURL = source.URL
	event := &testEvent{method: "POST", url: "http://local/v2/privacy/my_identity_export", body: []byte(`{}`), headers: map[string]string{"Authorization": "Bearer caller", "Content-Type": "application/json"}}
	if v2Privacy(event, "/v2/privacy/my_identity_export").StatusCode != 503 || leaked {
		t.Fatal("redirect was followed")
	}
}
