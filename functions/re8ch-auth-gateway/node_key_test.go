package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestNodeKeyRoutes(t *testing.T) {
	const node = "11111111-1111-4111-8111-111111111111"
	challenge := "userhub:node:v1:" + node + ":fixture"
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	enc := base64.RawURLEncoding.EncodeToString
	stored, down := "", false
	authority := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var in map[string]any
		_ = json.NewDecoder(r.Body).Decode(&in)
		if down || r.Header.Get("Authorization") != "Bearer service" {
			http.Error(w, "{}", 500)
			return
		}
		var out any
		switch strings.TrimPrefix(r.URL.Path, "/rpc/") {
		case "node_key_request":
			out = map[string]string{"nodeId": node, "userCode": "BCDFGHJK", "expiresAt": "2030-01-01T00:00:00Z"}
		case "node_key_challenge":
			out = map[string]string{"state": "approved", "challenge": challenge}
		case "node_key_lookup":
			out = map[string]string{"publicKey": enc(pub)}
		case "node_key_exchange":
			stored = in["p_hash"].(string)
			out = map[string]string{"expiresAt": "2030-01-01T00:00:00Z"}
		case "node_key_identity", "node_key_leave":
			if stored != "" && in["p_hash"] == stored {
				out = map[string]string{"nodeId": node, "audience": "8i-node"}
			}
		}
		_ = json.NewEncoder(w).Encode(out)
	}))
	defer authority.Close()
	old := identityRWURL
	identityRWURL = authority.URL
	defer func() { identityRWURL = old }()
	t.Setenv("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "service")

	call := func(action string, body any, headers map[string]string) (int, map[string]any) {
		raw, _ := json.Marshal(body)
		r := nodeKey(&testEvent{method: "POST", body: raw, headers: headers}, action)
		out := map[string]any{}
		_ = json.Unmarshal(r.Body, &out)
		return r.StatusCode, out
	}
	pair := map[string]string{"publicKey": enc(pub), "name": "My Mac", "platform": "macos"}
	if status, out := call("pair", pair, nil); status != 200 || out["userCode"] != "BCDF-GHJK" || out["nodeId"] != node {
		t.Fatalf("pair: %d %v", status, out)
	}
	for name, body := range map[string]any{
		"short key": map[string]string{"publicKey": "AAAA", "name": "x", "platform": "macos"},
		"no name":   map[string]string{"publicKey": enc(pub), "name": " ", "platform": "macos"},
		"platform":  map[string]string{"publicKey": enc(pub), "name": "x", "platform": "plan9"},
		"unknown":   map[string]string{"publicKey": enc(pub), "name": "x", "platform": "macos", "owner": "someone"},
	} {
		if status, _ := call("pair", body, nil); status != 400 {
			t.Fatalf("%s: %d", name, status)
		}
	}
	if status, _ := call("pair", pair, map[string]string{"Origin": "https://example.com"}); status != 401 {
		t.Fatalf("browser origin accepted: %d", status)
	}
	if status, out := call("challenge", map[string]string{"nodeId": node}, nil); status != 200 || out["challenge"] != challenge {
		t.Fatalf("challenge: %d %v", status, out)
	}

	proof := func(text string, key ed25519.PrivateKey) map[string]string {
		return map[string]string{"nodeId": node, "challenge": text, "signature": enc(ed25519.Sign(key, []byte(text)))}
	}
	_, other, _ := ed25519.GenerateKey(rand.Reader)
	centurion := "userhub:centurion:re8ch:v1:fixture"
	for name, body := range map[string]any{"wrong key": proof(challenge, other), "other protocol": proof(centurion, priv)} {
		if status, _ := call("token", body, nil); status != 401 || stored != "" {
			t.Fatalf("%s: %d", name, status)
		}
	}
	status, out := call("token", proof(challenge, priv), nil)
	token, _ := out["accessToken"].(string)
	if status != 200 || !nodeBearer.MatchString("Bearer "+token) || out["scope"] != "node:tasks" || strings.Contains(stored, token) {
		t.Fatalf("token: %d %v", status, out)
	}

	bearer := map[string]string{"Authorization": "Bearer " + token}
	if status, out := call("identity", nil, bearer); status != 200 || out["nodeId"] != node {
		t.Fatalf("identity: %d %v", status, out)
	}
	for _, header := range []string{"", "Bearer eyJhbGciOi.user.jwt", "Bearer 8in_" + strings.Repeat("A", 43)} {
		if status, _ := call("identity", nil, map[string]string{"Authorization": header}); status != 401 {
			t.Fatalf("accepted %q: %d", header, status)
		}
	}
	// An outage is not a denial: the node must keep its enrolment and retry.
	down = true
	if status, _ := call("identity", nil, bearer); status != 503 {
		t.Fatalf("outage: %d", status)
	}
}
