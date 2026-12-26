//go:build server

package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func TestPlatformUsersSchemathesis(t *testing.T) {
	binary := os.Getenv("SCHEMATHESIS_BIN")
	if binary == "" {
		t.Skip("set SCHEMATHESIS_BIN to run HTTP contract suite")
	}
	userFixture(t)
	api := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, err := readRequestBody(r)
		if err != nil {
			http.Error(w, "invalid body", 400)
			return
		}
		resp := route(&httpEvent{req: r, body: body})
		w.Header().Set("Content-Type", resp.ContentType)
		for k, v := range resp.Headers {
			w.Header().Set(k, fmt.Sprint(v))
		}
		w.WriteHeader(resp.StatusCode)
		w.Write(resp.Body)
	}))
	defer api.Close()
	schema, err := filepath.Abs("../../openapi/identity-users.yaml")
	if err != nil {
		t.Fatal(err)
	}
	command := exec.Command(binary, "run", schema, "--url", api.URL, "--header", "Authorization: Bearer caller", "--checks", "all", "--no-shrink", "--max-examples", "100", "--max-time", "120", "--max-failures", "1", "--workers", "1")
	command.Dir = t.TempDir()
	command.Env = append(os.Environ(), "SCHEMATHESIS_HOOKS=identity_users_hooks", "PYTHONPATH="+filepath.Join(filepath.Dir(filepath.Dir(schema)), "tests"))
	command.Stdout = os.Stdout
	command.Stderr = os.Stderr
	err = command.Run()
	if err != nil {
		t.Fatal(err)
	}
}

func TestUserIDPathKeepsEscapedQuestionMark(t *testing.T) {
	userFixture(t)
	req := httptest.NewRequest(http.MethodDelete, "/v2/users/%3Finvalid?mode=probe", nil)
	req.Header.Set("Authorization", "Bearer caller")
	event := &httpEvent{req: req}
	if got := route(event); got.StatusCode != http.StatusBadRequest {
		t.Fatalf("invalid user id returned %d, want 400", got.StatusCode)
	}
	if requestURL(event).RawQuery != "mode=probe" {
		t.Fatal("path data leaked into query")
	}
}
