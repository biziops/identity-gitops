package main

import (
	"bytes"
	"encoding/json"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"
)

// Match the gateway's wire representation exactly. Round-tripping compact JSON
// also rejects duplicate fields, aliases, unknown fields and explicit nulls.
func reviewedInputs(raw []byte, now time.Time) bool {
	var policy []inputGrant
	var buf bytes.Buffer
	if len(raw) > 1<<20 || json.Unmarshal(raw, &policy) != nil || policy == nil || json.Compact(&buf, raw) != nil {
		return false
	}
	canonical, err := json.Marshal(policy)
	if err != nil || !bytes.Equal(buf.Bytes(), canonical) {
		return false
	}
	type match struct {
		scope                           inputScope
		namespace, account, uid, issuer string
	}
	seen := map[match]bool{}
	for _, g := range policy {
		id := g.Identity
		key := match{g.Scope, id.Namespace, id.Account, id.AccountUID, id.Issuer}
		issuer, err := url.Parse(id.Issuer)
		if !g.Scope.valid() || seen[key] || id.Organization != g.Scope.Tenant || !workloadName.MatchString(id.Installation) ||
			!workloadName.MatchString(id.Namespace) || !workloadName.MatchString(id.Account) || !workloadName.MatchString(id.AccountUID) ||
			err != nil || issuer.Scheme != "https" || issuer.Hostname() == "" || issuer.User != nil || issuer.RawQuery != "" || issuer.Fragment != "" ||
			g.ExpiresAt.Location() != time.UTC || !g.ExpiresAt.After(now) {
			return false
		}
		seen[key] = true
		if g.Scope.Kind == "secret" {
			if !inputLabel.MatchString(g.SecretName) || !inputVersion.MatchString(g.SecretKey) || strings.Contains(g.SecretKey, "..") || g.SecretKey == "." {
				return false
			}
		} else if g.SecretName != "" || g.SecretKey != "" {
			return false
		}
	}
	return true
}

func TestReviewedInputPolicy(t *testing.T) {
	raw, err := os.ReadFile("../../releases/identity-access-workload-inputs/grants.json")
	// Expiry is enforced at publication and again at every live decision.
	var now time.Time
	if os.Getenv("PUBLISH_INPUT_POLICY") == "true" {
		now = time.Now().UTC()
	}
	if err != nil || !reviewedInputs(raw, now) {
		t.Fatal("expected canonical, unique, scoped workload input grants")
	}
}

func TestInputPolicyBoundary(t *testing.T) {
	now := time.Now().UTC().Truncate(time.Second)
	grant := inputGrant{
		Scope:    inputScope{Tenant: "demo", Workload: "demo/service", Revision: "sha256:" + strings.Repeat("a", 64), Phase: "runtime", ResourceRef: "binding://demo/provider/" + strings.Repeat("b", 32), Version: "r1", Operation: "read", Audience: "workload-executor", Kind: "secret", Target: "env/config", TemplateSHA256: strings.Repeat("c", 64)},
		Identity: workloadBinding{"demo", "runtime", "platform", "executor", "uid", "https://cluster.example"}, ExpiresAt: now.Add(time.Hour), SecretName: "demo-r1", SecretKey: "settings",
	}
	policy := func(grants ...inputGrant) []byte { b, _ := json.Marshal(grants); return b }
	good := policy(grant)
	if !reviewedInputs(good, now) || !reviewedInputs([]byte("[]"), now) {
		t.Fatal("valid policy rejected")
	}
	other := grant
	other.Identity.Installation = "another"
	if reviewedInputs(good, grant.ExpiresAt) || reviewedInputs(policy(grant, other), now) {
		t.Fatal("expired or ambiguous grant accepted")
	}
	for _, bad := range []string{"null", strings.Replace(string(good), `"scope":`, `"scope":{},"scope":`, 1), strings.Replace(string(good), `"scope":`, `"token":"unexpected","scope":`, 1)} {
		if reviewedInputs([]byte(bad), now) {
			t.Fatal("invalid field accepted")
		}
	}
	for _, mutate := range []func(*inputGrant){
		func(g *inputGrant) { g.Identity.Organization = "other" },
		func(g *inputGrant) { g.Identity.Issuer = "https://user@cluster.example" },
		func(g *inputGrant) { g.Scope.Phase = "build" },
		func(g *inputGrant) { g.SecretKey = ".." },
		func(g *inputGrant) { g.Scope.Target = "../escape" },
	} {
		g := grant
		mutate(&g)
		if reviewedInputs(policy(g), now) {
			t.Fatal("invalid grant accepted")
		}
	}
}
