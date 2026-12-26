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
	const subject = "a5881e3d-c8ca-4662-9d0f-bd41b3e79dcd"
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

func TestCenturionDoesNotUseManagedSessions(t *testing.T) {
	for _, id := range []string{
		"a5881e3d-c8ca-4662-9d0f-bd41b3e79dcd",
		"789281c2-4061-4e77-b9fd-39d7cec19a86",
		"01c1f48a-4dbb-41c3-b40f-91eaf95601d3",
		"684ba73e-9b76-4304-a596-b1b79369503c",
		"c0205824-f743-4fb2-829e-fc5787c37332",
		"45904ee8-df18-48f2-b5aa-0366a8631a47",
		"c5eb8c4e-b5df-4fdb-85d8-ef0efabe1f82",
		"8336188a-26d4-4f98-98e8-04a4afda6bd3",
		"89231e9b-a323-4034-80a3-c04e068269f7",
		"719d72b1-ce78-467a-9cdf-76c852ebf379",
	} {
		if managedAdminAgentCanonical(id) {
			t.Fatal("retired account routed to managed administrator sessions")
		}
	}
}
