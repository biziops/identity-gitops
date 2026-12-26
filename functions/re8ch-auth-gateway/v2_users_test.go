package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
)

// A stateful GoTrue/PostgREST protocol fixture. SQL authorization is independently
// exercised against PostgreSQL by tests/platform_session_migration.sh.
func userFixture(t *testing.T) (*httptest.Server, *int) {
	t.Helper()
	var mu sync.Mutex
	users := map[string]map[string]any{}
	calls, next := 0, 1
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		defer mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		token := r.Header.Get("Authorization")
		if r.URL.Path == "/user" {
			if token != "Bearer caller" && token != "Bearer ordinary" {
				w.WriteHeader(401)
				fmt.Fprint(w, `{}`)
				return
			}
			fmt.Fprint(w, `{"id":"11111111-1111-1111-1111-111111111111"}`)
			return
		}
		if r.URL.Path == "/rpc/platform_session_entitlement" {
			json.NewEncoder(w).Encode(map[string]any{"subject": "11111111-1111-1111-1111-111111111111", "sessionId": "login", "platformAdmin": token == "Bearer caller"})
			return
		}
		calls++
		var body map[string]any
		json.NewDecoder(r.Body).Decode(&body)
		fail := func(status int) { w.WriteHeader(status); fmt.Fprint(w, `{"code":"P0002","message":"user not found"}`) }
		if strings.HasPrefix(r.URL.Path, "/rpc/") {
			if token != "Bearer caller" {
				t.Error("RPC caller lost")
			}
			id, _ := body["p_user_id"].(string)
			switch r.URL.Path {
			case "/rpc/platform_agent_password_write_allowed":
				fmt.Fprint(w, "true")
				return
			case "/rpc/platform_users":
				if id != "" {
					if u, ok := users[id]; ok && u["deleted"] != true {
						json.NewEncoder(w).Encode(u)
					} else {
						fail(404)
					}
					return
				}
				list := []map[string]any{}
				for _, u := range users {
					if u["deleted"] != true {
						list = append(list, u)
					}
				}
				json.NewEncoder(w).Encode(map[string]any{"users": list})
				return
			case "/rpc/platform_user_update":
				u, ok := users[id]
				if !ok || u["deleted"] == true {
					fail(404)
					return
				}
				u["displayName"] = strings.TrimSpace(body["p_display_name"].(string))
				json.NewEncoder(w).Encode(u)
				return
			case "/rpc/platform_user_delete_guard":
				if u, ok := users[id]; !ok || u["deleted"] == true {
					fail(404)
					return
				}
				fmt.Fprint(w, `{"personalOrganizations":[]}`)
				return
			}
		}
		if token != "Bearer test-service-key" {
			t.Error("service credential missing")
		}
		if r.Method == "POST" && r.URL.Path == "/admin/users" {
			email, _ := body["email"].(string)
			for _, u := range users {
				if u["email"] == email {
					w.WriteHeader(422)
					fmt.Fprint(w, `{"error_code":"email_exists"}`)
					return
				}
			}
			confirmed, ok := body["email_confirm"].(bool)
			if !ok || body["password"] != nil {
				t.Error("invalid confirmation or password field")
			}
			id := fmt.Sprintf("22222222-2222-2222-2222-%012d", next)
			next++
			metadata := body["user_metadata"].(map[string]any)
			name, _ := metadata["full_name"].(string)
			users[id] = map[string]any{"id": id, "email": email, "displayName": name, "createdAt": "2026-10-03T00:00:00Z", "emailConfirmed": confirmed, "deleted": false}
			confirmedAt := any(nil)
			if confirmed {
				confirmedAt = "2026-12-01T00:00:00Z"
			}
			json.NewEncoder(w).Encode(map[string]any{"id": id, "email": email, "created_at": "2026-10-03T00:00:00Z", "email_confirmed_at": confirmedAt, "user_metadata": metadata, "app_metadata": map[string]any{"private": "must not leak"}})
			return
		}
		if strings.HasPrefix(r.URL.Path, "/admin/users/") && r.Method == "GET" {
			id := strings.TrimPrefix(r.URL.Path, "/admin/users/")
			u, ok := users[id]
			if !ok {
				fail(404)
				return
			}
			confirmedAt := any(nil)
			if u["emailConfirmed"] == true {
				confirmedAt = "2026-12-01T00:00:00Z"
			}
			deletedAt := any(nil)
			if u["deleted"] == true {
				deletedAt = "2026-12-01T01:00:00Z"
			}
			json.NewEncoder(w).Encode(map[string]any{"id": id, "email": u["email"], "created_at": u["createdAt"],
				"email_confirmed_at": confirmedAt, "deleted_at": deletedAt, "user_metadata": map[string]any{"full_name": u["displayName"]}})
			return
		}
		if strings.HasPrefix(r.URL.Path, "/admin/users/") && r.Method == "PUT" {
			id := strings.TrimPrefix(r.URL.Path, "/admin/users/")
			u, ok := users[id]
			if !ok {
				fail(404)
				return
			}
			if password, settingPassword := body["password"].(string); settingPassword {
				if len(body) != 1 || len(password) < 12 {
					t.Error("password request was not narrowly bound")
				}
			} else if body["email_confirm"] != true || body["email"] != nil || len(body) != 1 {
				t.Error("confirmation request was not narrowly bound")
			}
			if body["email_confirm"] == true {
				u["emailConfirmed"] = true
			}
			confirmedAt := any(nil)
			if u["emailConfirmed"] == true {
				confirmedAt = "2026-12-01T00:00:00Z"
			}
			json.NewEncoder(w).Encode(map[string]any{"id": id, "email": u["email"], "created_at": u["createdAt"],
				"email_confirmed_at": confirmedAt, "user_metadata": map[string]any{"full_name": u["displayName"]}})
			return
		}
		if r.Method == "DELETE" {
			id := strings.TrimPrefix(r.URL.Path, "/admin/users/")
			if body["should_soft_delete"] != true {
				t.Error("hard delete")
			}
			if u, ok := users[id]; ok {
				u["deleted"] = true
			}
			fmt.Fprint(w, `{}`)
			return
		}
		fail(404)
	}))
	oldAuth, oldRW := identityAuthURL, identityRWURL
	identityAuthURL, identityRWURL = upstream.URL, upstream.URL
	t.Setenv("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "test-service-key")
	t.Cleanup(func() { identityAuthURL, identityRWURL = oldAuth, oldRW; upstream.Close() })
	return upstream, &calls
}

func TestPlatformUserPasswordWriteIsBoundedAndNeverReturned(t *testing.T) {
	userFixture(t)
	call := func(path, body string) (int, []byte) {
		e := &testEvent{method: "POST", path: path, body: []byte(body), headers: map[string]string{"Authorization": "Bearer caller"}}
		res := v2Users(e, path)
		return res.StatusCode, res.Body
	}
	create := &testEvent{method: "POST", path: "/v2/users", body: []byte(`{"email":"eclipse@example.com","emailConfirmed":true}`), headers: map[string]string{"Authorization": "Bearer caller"}}
	created := v2Users(create, "/v2/users")
	var user map[string]any
	json.Unmarshal(created.Body, &user)
	path := "/v2/users/" + user["id"].(string) + "/set-password"
	for _, body := range []string{`null`, `{}`, `{"expectedEmail":"eclipse@example.com"}`, `{"expectedEmail":"eclipse@example.com","password":"short"}`, `{"expectedEmail":"wrong@example.com","password":"long-enough-secret"}`} {
		status, _ := call(path, body)
		want := 400
		if strings.Contains(body, "wrong@example.com") {
			want = 409
		}
		if status != want {
			t.Fatalf("bounded password write: %s => %d, want %d", body, status, want)
		}
	}
	secret := "write-only-long-secret"
	status, response := call(path, `{"expectedEmail":"eclipse@example.com","password":"`+secret+`"}`)
	if status != 200 || bytes.Contains(response, []byte(secret)) || bytes.Contains(response, []byte("password")) {
		t.Fatalf("password response was not write-only: %d %s", status, response)
	}
}

func TestPlatformUserActionsTreatSoftDeletedIdentityAsMissing(t *testing.T) {
	userFixture(t)
	call := func(method, path, body string) (int, map[string]any) {
		e := &testEvent{method: method, path: path, body: []byte(body), headers: map[string]string{"Authorization": "Bearer caller"}}
		res := v2Users(e, path)
		var out map[string]any
		json.Unmarshal(res.Body, &out)
		return res.StatusCode, out
	}
	status, created := call("POST", "/v2/users", `{"email":"deleted@example.com","displayName":"Deleted"}`)
	if status != 201 {
		t.Fatalf("create: %d %v", status, created)
	}
	base := "/v2/users/" + created["id"].(string)
	status, _ = call("DELETE", base, "")
	if status != 200 {
		t.Fatalf("delete: %d", status)
	}
	for _, action := range []struct {
		path string
		body string
	}{
		{base + "/confirm-email", `{"expectedEmail":"deleted@example.com"}`},
		{base + "/set-password", `{"expectedEmail":"deleted@example.com","password":"write-only-long-secret"}`},
	} {
		status, response := call("POST", action.path, action.body)
		errorBody, _ := response["error"].(map[string]any)
		if status != 404 || errorBody["code"] != "user_not_found" {
			t.Fatalf("soft-deleted action: %s => %d %v", action.path, status, response)
		}
	}
}

func TestPlatformUserCRUDAndAuthorization(t *testing.T) {
	_, calls := userFixture(t)
	call := func(method, path, body, token string) (int, map[string]any) {
		e := &testEvent{method: method, path: path, body: []byte(body), headers: map[string]string{"Authorization": token}}
		res := v2Users(e, path)
		var out map[string]any
		json.Unmarshal(res.Body, &out)
		return res.StatusCode, out
	}
	for _, token := range []string{"", "Bearer invalid", "Bearer ordinary"} {
		for _, op := range []struct{ method, path string }{{"GET", "/v2/users"}, {"POST", "/v2/users"}, {"GET", "/v2/users/22222222-2222-2222-2222-222222222222"}, {"PATCH", "/v2/users/22222222-2222-2222-2222-222222222222"}, {"DELETE", "/v2/users/22222222-2222-2222-2222-222222222222"}, {"POST", "/v2/users/22222222-2222-2222-2222-222222222222/confirm-email"}} {
			status, _ := call(op.method, op.path, `{"email":"test@example.com","displayName":"Test"}`, token)
			if status != 401 && status != 403 {
				t.Fatalf("unauthorized accepted: %d", status)
			}
		}
	}
	if *calls != 0 {
		t.Fatal("unauthorized request reached privileged upstream")
	}
	status, u := call("POST", "/v2/users", `{"email":"test@example.com","displayName":"Test"}`, "Bearer caller")
	if status != 201 || u["emailConfirmed"] != false || len(u) != 6 {
		t.Fatalf("create: %d %v", status, u)
	}
	path := "/v2/users/" + u["id"].(string)
	for _, op := range []struct{ method, path, body string }{{"GET", path, ""}, {"GET", "/v2/users", ""}, {"PATCH", path, `{"displayName":"Changed"}`}, {"DELETE", path, ""}} {
		status, out := call(op.method, op.path, op.body, "Bearer caller")
		if status != 200 {
			t.Fatalf("%s: %d %v", op.method, status, out)
		}
		if op.method == "PATCH" && out["displayName"] != "Changed" {
			t.Fatal("update lost")
		}
	}
	for _, method := range []string{"GET", "PATCH", "DELETE"} {
		status, _ = call(method, path, `{"displayName":"Gone"}`, "Bearer caller")
		if status != 404 {
			t.Fatalf("deleted resource %s: %d", method, status)
		}
	}
	for _, body := range []string{`null`, `{}`, `{"email":"bad"}`, `{"Email":"case@example.com"}`, `{"email":"a@example.com","email_confirm":true}`, `{"email":"a@example.com","emailConfirmed":"true"}`, `{"email":"a@example.com","password":"secret"}`, `{"email":"a@example.com","displayName":" "}`} {
		status, _ = call("POST", "/v2/users", body, "Bearer caller")
		if status != 400 {
			t.Fatalf("invalid request accepted: %d", status)
		}
	}
	status, _ = call("DELETE", "/v2/users/11111111-1111-1111-1111-111111111111", "", "Bearer caller")
	if status != 409 {
		t.Fatal("self deletion allowed")
	}
	status, u = call("POST", "/v2/users", `{"email":"confirmed@example.com","emailConfirmed":true}`, "Bearer caller")
	if status != 201 || u["emailConfirmed"] != true {
		t.Fatalf("explicit confirmed create: %d %v", status, u)
	}
}

func TestPlatformUserEmailConfirmationIsExplicitAndIdempotent(t *testing.T) {
	_, calls := userFixture(t)
	call := func(method, path, body string) (int, map[string]any) {
		e := &testEvent{method: method, path: path, body: []byte(body), headers: map[string]string{"Authorization": "Bearer caller"}}
		res := v2Users(e, path)
		var out map[string]any
		json.Unmarshal(res.Body, &out)
		return res.StatusCode, out
	}
	status, created := call("POST", "/v2/users", `{"email":"aurora@example.com","displayName":"Aurora"}`)
	if status != 201 {
		t.Fatalf("create: %d %v", status, created)
	}
	path := "/v2/users/" + created["id"].(string) + "/confirm-email"
	for _, body := range []string{`null`, `{}`, `{"expectedEmail":null}`, `{"expectedEmail":"bad"}`, `{"expectedEmail":"aurora@example.com","password":"secret"}`} {
		status, _ = call("POST", path, body)
		if status != 400 {
			t.Fatalf("invalid confirmation accepted: %s => %d", body, status)
		}
	}
	status, _ = call("POST", path, `{"expectedEmail":"eclipse@example.com"}`)
	if status != 409 {
		t.Fatalf("email mismatch accepted: %d", status)
	}
	before := *calls
	status, confirmed := call("POST", path, `{"expectedEmail":"aurora@example.com"}`)
	if status != 200 || confirmed["emailConfirmed"] != true || len(confirmed) != 6 || *calls-before != 2 {
		t.Fatalf("confirm: %d %v calls=%d", status, confirmed, *calls-before)
	}
	before = *calls
	status, confirmed = call("POST", path, `{"expectedEmail":"aurora@example.com"}`)
	if status != 200 || confirmed["emailConfirmed"] != true || *calls-before != 1 {
		t.Fatalf("idempotent confirm: %d %v calls=%d", status, confirmed, *calls-before)
	}
	status, _ = call("POST", "/v2/users/33333333-3333-3333-3333-333333333333/confirm-email", `{"expectedEmail":"missing@example.com"}`)
	if status != 404 {
		t.Fatalf("missing identity accepted: %d", status)
	}
}

func TestUserPaginationUsesJSONNumbers(t *testing.T) {
	userFixture(t)
	for _, c := range []struct {
		query  string
		status int
	}{
		{"page=1", 200}, {"page=1e0", 200}, {"perPage=100", 200}, {"page=10001", 400}, {"page=0", 400}, {"page=%226%22", 400}, {"page=true", 400}, {"page=1.5", 400}, {"perPage=101", 400}, {"page=1&page=2", 400}, {"page=1;ignored=2", 400}, {"page=%zz", 400},
	} {
		e := &testEvent{method: "GET", url: "http://local/v2/users?" + c.query, headers: map[string]string{"Authorization": "Bearer caller"}}
		result := v2Users(e, "/v2/users")
		if result.StatusCode != c.status {
			t.Fatalf("%s: %d", c.query, result.StatusCode)
		}
	}
}
