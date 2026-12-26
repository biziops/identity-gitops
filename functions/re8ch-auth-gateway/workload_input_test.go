package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestWorkloadInputDecision(t *testing.T) {
	now := time.Now().UTC().Truncate(time.Second)
	file := filepath.Join(t.TempDir(), "grants.json")
	id := workloadBinding{"acme", "builder", "executors", "builder", "abc-123", "https://cluster.example"}
	scope := inputScope{Tenant: "acme", Workload: "acme/demo", Phase: "build", ResourceRef: "binding://acme/provider/" + strings.Repeat("a", 32), Version: "v2", Operation: "read", Audience: "harbor-supply-chain-worker", Kind: "file", Target: "config/app.json", SHA256: strings.Repeat("b", 64), TemplateSHA256: strings.Repeat("c", 64), SizeBytes: 32, Source: "https://github.com/acme/demo", Dockerfile: "Dockerfile", Revision: strings.Repeat("d", 40)}
	grant := inputGrant{Scope: scope, Identity: id, ExpiresAt: now.Add(2 * time.Minute)}
	status := reviewStatus{Authenticated: true, Audiences: []string{inputAudience}}
	status.User.Username = "system:serviceaccount:executors:builder"
	status.User.UID = id.AccountUID
	status.User.Extra = map[string][]string{"authentication.kubernetes.io/pod-uid": {"pod"}}
	handler := inputDecisionHandler(file, func(r *http.Request, a string) (reviewStatus, bool) {
		return status, a == inputAudience
	})
	marshal := func(v any) []byte {
		t.Helper()
		raw, err := json.Marshal(v)
		if err != nil {
			t.Fatal(err)
		}
		return raw
	}
	install := func(gs ...inputGrant) {
		t.Helper()
		if err := os.WriteFile(file, marshal(gs), 0600); err != nil {
			t.Fatal(err)
		}
	}
	claims := map[string]any{"aud": []string{inputAudience}, "iss": id.Issuer, "exp": now.Add(4 * time.Minute).Unix()}
	run := func(b []byte, want int) inputDecision {
		t.Helper()
		r := httptest.NewRequest("POST", "/auth/v1/workload-input-decision", bytes.NewReader(b))
		r.Header.Set("Authorization", "Bearer header."+base64.RawURLEncoding.EncodeToString(marshal(claims))+".sig")
		w := httptest.NewRecorder()
		handler(w, r)
		if w.Code != want || w.Header().Get("Cache-Control") != "no-store" {
			t.Fatalf("decision %d, wanted %d", w.Code, want)
		}
		var d inputDecision
		if want == 200 {
			if json.Unmarshal(w.Body.Bytes(), &d) != nil || !d.Allowed || d.BindingRef != scope.ResourceRef || !d.ExpiresAt.After(now) || d.ExpiresAt.After(time.Now().Add(time.Minute)) {
				t.Fatal("bad decision")
			}
		} else if w.Body.String() != "denied\n" {
			t.Fatal("denial disclosed details")
		}
		return d
	}
	run(marshal(scope), 403)
	install(grant)
	if d := run(marshal(scope), 200); d.SecretName != "" || d.SecretKey != "" {
		t.Fatal("file returned secret")
	}
	for _, edit := range []func(*inputScope){
		func(q *inputScope) {
			q.Tenant = "another"
			q.ResourceRef = strings.Replace(q.ResourceRef, "acme", "another", 1)
		},
		func(q *inputScope) { q.Workload = "acme/other" }, func(q *inputScope) { q.Revision = strings.Repeat("e", 40) },
		func(q *inputScope) { q.ResourceRef = "binding://acme/provider/" + strings.Repeat("b", 32) },
		func(q *inputScope) { q.Version = "v3" }, func(q *inputScope) { q.Operation = "write" }, func(q *inputScope) { q.Audience = "workload-executor" },
		func(q *inputScope) { q.Kind = "config" }, func(q *inputScope) { q.Target = "../outside" }, func(q *inputScope) { q.Target = "another.json" },
		func(q *inputScope) { q.SHA256 = strings.Repeat("d", 64) }, func(q *inputScope) { q.SizeBytes++ },
		func(q *inputScope) { q.Dockerfile = "other" }, func(q *inputScope) { q.Source += "-fork" }, func(q *inputScope) { q.TemplateSHA256 = strings.Repeat("a", 64) },
	} {
		s := scope
		edit(&s)
		run(marshal(s), 403)
	}
	for _, extra := range []string{`"phase":"build",`, `"PHASE":"build",`, `"extra":true,`, `"secretKey":null,`} {
		run(append([]byte("{"+extra), marshal(scope)[1:]...), 403)
	}
	expire := grant
	expire.ExpiresAt = now
	install(expire)
	run(marshal(scope), 403)
	install(grant, grant)
	run(marshal(scope), 403)
	install(grant)
	claims["aud"] = []string{inputAudience, "other"}
	run(marshal(scope), 403)
	claims["aud"] = []string{inputAudience}
	claims["exp"] = now.Unix()
	run(marshal(scope), 403)
	claims["exp"] = now.Add(30 * time.Second).Unix()
	status.User.UID = "substitution"
	run(marshal(scope), 403)
	status.User.UID = id.AccountUID
	if d := run(marshal(scope), 200); !d.ExpiresAt.Equal(now.Add(30 * time.Second)) {
		t.Fatal("decision outlives token")
	}
	secret := grant
	secret.Scope.Kind = "secret"
	secret.Scope.SizeBytes = 0
	secret.Scope.SHA256 = ""
	secret.SecretName = "opaque-v2"
	secret.SecretKey = "key"
	install(secret)
	run(marshal(secret.Scope), 200)
	runtime := secret
	runtime.Scope.Phase = "runtime"
	runtime.Scope.Audience = "workload-executor"
	runtime.Scope.Dockerfile = ""
	runtime.Scope.Source = ""
	runtime.Scope.Revision = "sha256:" + strings.Repeat("e", 64)
	run(marshal(runtime.Scope), 403)
	install(runtime)
	run(marshal(secret.Scope), 403)
	if d := run(marshal(runtime.Scope), 200); d.SecretName != "opaque-v2" || d.SecretKey != "key" {
		t.Fatal("missing approved binding")
	}
	install()
	run(marshal(runtime.Scope), 403)
}
