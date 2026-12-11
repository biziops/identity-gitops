package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"reflect"
	"testing"
)

func TestCanonicalOIDCGroupsUsesLegacyIDAndServiceIdentity(t *testing.T) {
	oldURL, oldSecret := identityRWURL, identityJWTSecret
	defer func() { identityRWURL, identityJWTSecret = oldURL, oldSecret }()
	identityJWTSecret = "test-signing-key"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/rpc/auth_broker_groups" {
			t.Errorf("unexpected request: %s %s", r.Method, r.URL.Path)
		}
		if r.Header.Get("Authorization") == "" {
			t.Error("identity service token missing")
		}
		if r.Header.Get("Content-Type") != "application/json" {
			t.Error("JSON content type missing")
		}
		var input map[string]int64
		if err := json.NewDecoder(r.Body).Decode(&input); err != nil || input["p_legacy_user_id"] != 46 {
			t.Errorf("unexpected request body: %v, %v", input, err)
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`["tenant:re8ch:admin","re8ch:k8s-admins"]`))
	}))
	defer server.Close()
	identityRWURL = server.URL
	groups, err := canonicalOIDCGroups("re8ch:user:46")
	if err != nil {
		t.Fatal(err)
	}
	if got := combineOIDCGroups([]string{"tenant:re8ch:admin"}, groups); !reflect.DeepEqual(got, []string{"re8ch:k8s-admins", "tenant:re8ch:admin"}) {
		t.Fatalf("merged groups = %v", got)
	}
	if _, err := canonicalOIDCGroups("other:46"); err == nil {
		t.Fatal("accepted an untrusted subject")
	}
}
