package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestAgentEnrollment(t *testing.T) {
	pub, _, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	pk := base64.RawURLEncoding.EncodeToString(pub)
	id := "1295fa95-8b52-4344-a9e6-ff98ac26b37c"
	expires := time.Now().Add(time.Hour)
	p := enrollmentInput{Action: "request", Tenant: "re8ch", Subject: id, Runtime: &id, Public: &pk, Until: &expires}
	if !p.valid() {
		t.Fatal("valid request")
	}
	p.KeyID = &id
	if p.valid() {
		t.Fatal("client assigned key")
	}
	p.Action = "approve"
	if !p.valid() {
		t.Fatal("approval")
	}
	p.Tenant = "personal-" + id
	if p.valid() {
		t.Fatal("personal organization")
	}
	p.Tenant = "re8ch"
	p.Action = "revoke"
	if p.valid() {
		t.Fatal("ambiguous revocation")
	}
	p.Runtime, p.Public, p.Until = nil, nil, nil
	if !p.valid() {
		t.Fatal("revocation")
	}
	for _, e := range []*testEvent{{}, {headers: map[string]string{"Cookie": v2AccessName + "=fixture"}}} {
		if agentKeyEnrollment(e).StatusCode != 401 {
			t.Fatal("implicit credentials")
		}
	}
}

func TestEnrollmentForwardsOnlyCallerSession(t *testing.T) {
	const subject = "00000000-0000-4000-8000-000000000001"
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer fixture" || r.Header.Get("X-RE8CH-Custody-Service-Token") != "" {
			t.Error("wrong credential")
		}
		switch r.URL.Path {
		case "/auth/v1/user":
			json.NewEncoder(w).Encode(map[string]string{"id": subject})
		case "/rest/v1/rpc/platform_session_entitlement":
			json.NewEncoder(w).Encode(map[string]any{"subject": subject, "sessionId": "fixture", "platformAdmin": false})
		case "/rest/v1/rpc/agent_key_enrollment":
			var args map[string]any
			if json.NewDecoder(r.Body).Decode(&args) != nil || len(args) != 7 || args["p_subject"] != subject || args["p_tenant"] != "re8ch" || args["p_action"] != "request" || args["p_key"] != nil {
				t.Error("unexpected enrollment arguments")
			}
			json.NewEncoder(w).Encode(map[string]string{"state": "pending"})
		default:
			t.Errorf("unexpected path %s", r.URL.Path)
		}
	}))
	defer upstream.Close()
	a, b := identityAuthURL, identityRWURL
	identityAuthURL, identityRWURL = upstream.URL+"/auth/v1", upstream.URL+"/rest/v1"
	defer func() { identityAuthURL, identityRWURL = a, b }()
	body, _ := json.Marshal(map[string]string{"action": "request", "userId": subject, "runtimeUID": "00000000-0000-4000-8000-000000000002", "organizationRef": "re8ch", "publicKey": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAE", "validUntil": "2027-01-01T00:00:00Z"})
	resp := agentKeyEnrollment(&testEvent{method: "POST", body: body, headers: map[string]string{"Authorization": "Bearer fixture"}})
	if resp.StatusCode != 200 {
		t.Errorf("status %d", resp.StatusCode)
	}
}
