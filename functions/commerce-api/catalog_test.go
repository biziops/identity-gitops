package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
)

func TestPublicCatalog(t *testing.T) {
	const subject = "11111111-1111-1111-1111-111111111111"
	var writes atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Cookie") != "" {
			t.Error("forwarded cookie")
		}
		switch r.URL.Path {
		case "/v2/me":
			fmt.Fprintf(w, `{"identity":{"subject":%q}}`, subject)
		case "/v2/catalog-context":
			switch r.Header.Get("Authorization") {
			case "Bearer unavailable":
				w.WriteHeader(503)
				return
			case "Bearer unselected":
				w.WriteHeader(409)
				return
			case "Bearer expired":
				w.WriteHeader(401)
				return
			}
			role := "owner"
			if r.Header.Get("Authorization") == "Bearer viewer" {
				role = "member"
			}
			fmt.Fprintf(w, `{"userId":%q,"activeTenantRef":"org_one","memberships":[{"tenantRef":"org_one","status":"active","role":%q}]}`, subject, role)
		case "/rpc/mcp_catalog_action":
			writes.Add(1)
			if r.Header.Get("Content-Profile") != "commerce_api" || r.Header.Get("Authorization") == "Bearer owner" {
				t.Error("invalid RPC identity")
			}
			var in object
			if json.NewDecoder(r.Body).Decode(&in) != nil || in["p_actor"] != subject || in["p_owner"] != "org_one" || (in["p_action"] != "status" && in["p_action"] != "register") {
				t.Error("unexpected rpc")
			}
			if in["p_action"] == "register" {
				fmt.Fprint(w, `{"state":"requested"}`)
				return
			}
			fmt.Fprint(w, `{"state":"published"}`)
		default:
			t.Errorf("unexpected path %s", r.URL.Path)
			w.WriteHeader(404)
		}
	}))
	defer upstream.Close()
	t.Setenv("RE8CH_AUTH_BASE_URL", upstream.URL)
	t.Setenv("COMMERCE_RW_URL", upstream.URL)
	t.Setenv("COMMERCE_JWT_SECRET", strings.Repeat("x", 48))
	send := func(path, token, body string, status int, expected string) {
		r := httptest.NewRequest("POST", "/commerce"+path, bytes.NewBufferString(body))
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("Authorization", token)
		r.Header.Set("Cookie", "unused=1")
		w := httptest.NewRecorder()
		commerceHTTPHandler(w, r)
		if w.Code != status || !strings.Contains(w.Body.String(), expected) {
			t.Fatalf("unexpected result %d %s", w.Code, w.Body.String())
		}
	}
	const args = `{"action":"status","input":{"registrationRef":"mcpreg_44444444444444444444444444444444"}}`
	for _, endpoint := range []string{catalogPath, mcpPath} {
		send(endpoint, "Bearer unavailable", args, 503, "catalog_context_unavailable")
		send(endpoint, "Bearer unselected", args, 409, "active_organization_required")
		send(endpoint, "Bearer expired", args, 401, "unauthorized")
	}
	send(catalogPath, "", args, 401, "bearer_required")
	send(catalogPath, "Bearer viewer", args, 403, "tenant_manager_required")
	send(catalogPath, "Bearer owner", `{"owner":"other","action":"submit","input":{"x":1}}`, 400, "invalid_catalog_input")
	send(catalogPath, "Bearer owner", args, 200, "published")
	send(mcpPath, "Bearer owner", `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}`, 200, "serverInfo")
	send(mcpPath, "Bearer owner", `{"jsonrpc":"2.0","id":2,"method":"tools/list"}`, 200, catalogTool)
	send(mcpPath, "Bearer owner", `{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"invalid","arguments":`+args+`}}`, 200, "Unknown tool")
	send(mcpPath, "Bearer owner", `{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"bifurcate_catalog_action","arguments":`+args+`}}`, 200, "published")
	registration := `{"action":"register","input":{"name":"demo","operationKey":"demo-1","revisionNumber":1,"tools":[{"name":"echo","inputSchema":{"type":"object"}}]}}`
	send(catalogPath, "Bearer viewer", registration, 403, "tenant_manager_required")
	send(catalogPath, "Bearer owner", registration, 200, "requested")
	send(mcpPath, "Bearer owner", `{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"bifurcate_catalog_action","arguments":`+registration+`}}`, 200, "requested")
	if writes.Load() != 4 {
		t.Fatal("unexpected RPC count")
	}
}
