package main

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

type testEvent struct {
	method  string
	path    string
	url     string
	body    []byte
	headers map[string]string
}

func (e *testEvent) GetID() nuclio.ID                                  { return "test" }
func (e *testEvent) SetID(nuclio.ID)                                   {}
func (e *testEvent) SetTriggerInfoProvider(nuclio.TriggerInfoProvider) {}
func (e *testEvent) GetTriggerInfo() nuclio.TriggerInfoProvider        { return nil }
func (e *testEvent) GetContentType() string                            { return "application/json" }
func (e *testEvent) GetBody() []byte                                   { return e.body }
func (e *testEvent) GetBodyObject() interface{}                        { return e.body }
func (e *testEvent) GetHeader(name string) interface{}                 { return e.GetHeaderString(name) }
func (e *testEvent) GetHeaderByteSlice(name string) []byte             { return []byte(e.GetHeaderString(name)) }
func (e *testEvent) GetHeaderString(name string) string {
	if e.headers == nil {
		return ""
	}
	return e.headers[name]
}
func (e *testEvent) GetHeaderInt(string) (int, error)   { return 0, nil }
func (e *testEvent) GetHeaders() map[string]interface{} { return map[string]interface{}{} }
func (e *testEvent) GetField(string) interface{}        { return nil }
func (e *testEvent) GetFieldByteSlice(string) []byte    { return nil }
func (e *testEvent) GetFieldString(string) string       { return "" }
func (e *testEvent) GetFieldInt(string) (int, error)    { return 0, nil }
func (e *testEvent) GetFields() map[string]interface{}  { return map[string]interface{}{} }
func (e *testEvent) GetTimestamp() time.Time            { return time.Now() }
func (e *testEvent) GetPath() string                    { return e.path }
func (e *testEvent) GetURL() string {
	if e.url != "" {
		return e.url
	}
	return e.path
}
func (e *testEvent) GetMethod() string      { return e.method }
func (e *testEvent) GetShardID() int        { return 0 }
func (e *testEvent) GetTotalNumShards() int { return 0 }
func (e *testEvent) GetType() string        { return "" }
func (e *testEvent) GetTypeVersion() string { return "" }
func (e *testEvent) GetVersion() string     { return "" }
func (e *testEvent) GetLastInBatch() bool   { return true }
func (e *testEvent) GetOffset() int         { return 0 }
func (e *testEvent) GetTopic() string       { return "" }

func bodyMap(t *testing.T, resp nuclio.Response) map[string]any {
	t.Helper()
	var out map[string]any
	if err := json.Unmarshal(resp.Body, &out); err != nil {
		t.Fatal(err)
	}
	return out
}

func TestCallbackURLUsesPublicAuthRoute(t *testing.T) {
	event := &testEvent{url: "https://untrusted.example/api/auth/start", headers: map[string]string{
		"X-Forwarded-Host": "untrusted.example", "X-Forwarded-Proto": "http",
	}}
	for _, provider := range []string{"google", "apple", "github"} {
		want := "https://api.re8ch.com/auth/callback/" + provider
		if got := callbackURL(event, provider); got != want {
			t.Fatalf("callback for %s = %q, want %q", provider, got, want)
		}
	}
}

type rpcCall struct {
	route   string
	name    string
	payload map[string]any
}

type fakeRPC struct {
	calls []rpcCall
	fn    func(route, name string, payload map[string]any, auth string) (any, error)
}

func (f *fakeRPC) Call(route string, name string, payload map[string]any, auth string) (any, error) {
	f.calls = append(f.calls, rpcCall{route: route, name: name, payload: payload})
	if f.fn != nil {
		return f.fn(route, name, payload, auth)
	}
	return map[string]any{}, nil
}

func withRPC(t *testing.T, f *fakeRPC) {
	t.Helper()
	prev := rpcBackend
	rpcBackend = f
	t.Cleanup(func() { rpcBackend = prev })
}

type fakeOTPMailer struct {
	mails []otpMail
	err   error
}

func (f *fakeOTPMailer) SendOTP(mail otpMail) error {
	f.mails = append(f.mails, mail)
	return f.err
}

func withOTPMailer(t *testing.T, sender otpMailSender) {
	t.Helper()
	prev := otpSender
	otpSender = sender
	t.Cleanup(func() { otpSender = prev })
}

func TestMeReturnsAnonymousWithoutCookie(t *testing.T) {
	resp := route(&testEvent{method: "GET", path: "/auth/me"})
	if resp.StatusCode != 200 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
	body := bodyMap(t, resp)
	if body["identity"] != nil {
		t.Fatalf("expected anonymous identity, got %#v", body["identity"])
	}
}

func TestInternalVerifyRequiresToken(t *testing.T) {
	internalToken = "secret"
	defer func() { internalToken = "" }()
	resp := route(&testEvent{method: "POST", path: "/auth/internal/session/verify"})
	if resp.StatusCode != 403 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
}

func TestInternalVerifyReturnsDBBackedIdentity(t *testing.T) {
	internalToken = "secret"
	defer func() { internalToken = "" }()
	withRPC(t, &fakeRPC{fn: func(route, name string, payload map[string]any, auth string) (any, error) {
		if route != routeRO || name != "auth_session_verify" {
			t.Fatalf("unexpected rpc %s %s", route, name)
		}
		if payload["p_token_hash"] == "" {
			t.Fatal("missing token hash")
		}
		return map[string]any{
			"authenticated": true,
			"identity": map[string]any{
				"subject":       "re8ch:user:1",
				"issuer":        "https://api.re8ch.com/auth",
				"email":         "user@example.com",
				"emailVerified": true,
				"provider":      "google",
				"groups":        []any{"service:image:user"},
				"sessionId":     "sess-1",
				"deviceId":      "dev-1",
				"expiresAt":     time.Now().Add(time.Hour).Format(time.RFC3339),
			},
		}, nil
	}})
	cookie := cookieName + "=opaque-token"
	resp := route(&testEvent{
		method: "POST",
		path:   "/auth/internal/session/verify",
		headers: map[string]string{
			"Authorization": "Bearer secret",
			"Cookie":        cookie,
		},
	})
	if resp.StatusCode != 200 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
	body := bodyMap(t, resp)
	if body["authenticated"] != true {
		t.Fatalf("authenticated = %#v", body["authenticated"])
	}
	identity := body["identity"].(map[string]any)
	if !strings.EqualFold(identity["email"].(string), "user@example.com") {
		t.Fatalf("email = %#v", identity["email"])
	}
}

func TestOIDCConfigForAuthentik(t *testing.T) {
	t.Setenv("AUTHENTIK_OIDC_ISSUER", "https://auth.re8ch.com/application/o/re8ch-business/")
	t.Setenv("AUTHENTIK_OIDC_CLIENT_ID", "business-client")
	t.Setenv("AUTHENTIK_OIDC_CLIENT_SECRET", "business-secret")
	t.Setenv("AUTHENTIK_OIDC_SCOPES", "openid email profile groups")
	cfg := oidcConfigFor("passkey")
	if cfg.Name != "authentik" {
		t.Fatalf("name = %q", cfg.Name)
	}
	if err := cfg.validate(); err != nil {
		t.Fatal(err)
	}
	if got := strings.Join(cfg.Scopes, " "); got != "openid email profile groups" {
		t.Fatalf("scopes = %q", got)
	}
}

func TestOIDCConfigForDex(t *testing.T) {
	t.Setenv("DEX_OIDC_ISSUER", "https://dex.re8ch.com")
	t.Setenv("DEX_OIDC_CLIENT_ID", "re8ch-auth-gateway")
	t.Setenv("DEX_OIDC_CLIENT_SECRET", "dex-secret")
	cfg := oidcConfigFor("dex")
	if cfg.Name != "dex" || cfg.Issuer != "https://dex.re8ch.com" {
		t.Fatalf("cfg = %#v", cfg)
	}
	if err := cfg.validate(); err != nil {
		t.Fatal(err)
	}
}

func TestEmailOTPStartIssuesChallenge(t *testing.T) {
	otpExposeCode = true
	defer func() { otpExposeCode = false }()
	withRPC(t, &fakeRPC{fn: func(route, name string, payload map[string]any, auth string) (any, error) {
		if route != routeRW || name != "auth_otp_issue" {
			t.Fatalf("unexpected rpc %s %s", route, name)
		}
		if payload["p_email"] != "user@example.com" || payload["p_code_hash"] == "" {
			t.Fatalf("bad payload %#v", payload)
		}
		return map[string]any{"challengeId": float64(7), "expiresAt": time.Now().Add(time.Minute).Format(time.RFC3339)}, nil
	}})
	body := []byte(`{"email":"User@Example.com","service":"image","returnTo":"/en/#registry-control"}`)
	resp := route(&testEvent{method: "POST", path: "/auth/otp/start", body: body})
	if resp.StatusCode != 202 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
	out := bodyMap(t, resp)
	if out["debugCode"] == "" {
		t.Fatalf("expected debug code in test mode: %#v", out)
	}
}

func TestEmailOTPStartSendsSMTPWhenConfigured(t *testing.T) {
	oldDelivery := emailDelivery
	emailDelivery = "smtp"
	defer func() { emailDelivery = oldDelivery }()
	mailer := &fakeOTPMailer{}
	withOTPMailer(t, mailer)
	withRPC(t, &fakeRPC{fn: func(route, name string, payload map[string]any, auth string) (any, error) {
		if route != routeRW || name != "auth_otp_issue" {
			t.Fatalf("unexpected rpc %s %s", route, name)
		}
		if payload["p_delivery"] != "smtp" {
			t.Fatalf("delivery = %#v", payload["p_delivery"])
		}
		return map[string]any{"challengeId": float64(8), "expiresAt": time.Now().Add(time.Minute).Format(time.RFC3339)}, nil
	}})
	body := []byte(`{"email":"user@example.com","service":"image"}`)
	resp := route(&testEvent{method: "POST", path: "/auth/otp/start", body: body})
	if resp.StatusCode != 202 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
	if len(mailer.mails) != 1 {
		t.Fatalf("mail count = %d", len(mailer.mails))
	}
	if mailer.mails[0].To != "user@example.com" || mailer.mails[0].Code == "" {
		t.Fatalf("bad mail %#v", mailer.mails[0])
	}
	out := bodyMap(t, resp)
	if out["delivery"] != "smtp" {
		t.Fatalf("delivery response = %#v", out["delivery"])
	}
}

func TestEmailOTPVerifyCreatesSessionCookie(t *testing.T) {
	withRPC(t, &fakeRPC{fn: func(route, name string, payload map[string]any, auth string) (any, error) {
		if route != routeRW || name != "auth_otp_consume" {
			t.Fatalf("unexpected rpc %s %s", route, name)
		}
		for _, key := range []string{"p_code_hash", "p_session_token_hash", "p_device_key"} {
			if payload[key] == "" {
				t.Fatalf("missing %s in %#v", key, payload)
			}
		}
		return map[string]any{
			"authenticated": true,
			"identity": map[string]any{
				"subject":       "re8ch:user:1",
				"issuer":        "https://api.re8ch.com/auth",
				"email":         "user@example.com",
				"emailVerified": true,
				"provider":      "email_otp",
				"sessionId":     "11",
				"deviceId":      "22",
				"expiresAt":     time.Now().Add(time.Hour).Format(time.RFC3339),
			},
		}, nil
	}})
	body := []byte(`{"email":"user@example.com","code":"123456","service":"image"}`)
	resp := route(&testEvent{method: "POST", path: "/auth/otp/verify", body: body, headers: map[string]string{"User-Agent": "test"}})
	if resp.StatusCode != 200 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
	if !strings.Contains(fmt.Sprint(resp.Headers["Set-Cookie"]), cookieName+"=") {
		t.Fatalf("missing session cookie: %#v", resp.Headers)
	}
	out := bodyMap(t, resp)
	identity := out["identity"].(map[string]any)
	if identity["provider"] != "email_otp" {
		t.Fatalf("provider = %#v", identity["provider"])
	}
}

func TestPhoneOTPStartIssuesChallenge(t *testing.T) {
	oldExpose, oldDelivery := phoneOTPExposeCode, phoneSMSDelivery
	phoneOTPExposeCode, phoneSMSDelivery = true, "mock"
	defer func() {
		phoneOTPExposeCode = oldExpose
		phoneSMSDelivery = oldDelivery
	}()
	withRPC(t, &fakeRPC{fn: func(route, name string, payload map[string]any, auth string) (any, error) {
		if route != routeRW || name != "auth_otp_issue" {
			t.Fatalf("unexpected rpc %s %s", route, name)
		}
		if payload["p_provider"] != "phone_otp" || payload["p_email"] != "phone:+8613812345678" {
			t.Fatalf("bad payload %#v", payload)
		}
		if payload["p_code_hash"] == "" {
			t.Fatalf("missing code hash in %#v", payload)
		}
		return map[string]any{"challengeId": float64(9), "expiresAt": time.Now().Add(time.Minute).Format(time.RFC3339)}, nil
	}})
	body := []byte(`{"phone":"138 1234 5678","service":"image","returnTo":"/en/space/"}`)
	resp := route(&testEvent{method: "POST", path: "/auth/phone/start", body: body})
	if resp.StatusCode != 202 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
	out := bodyMap(t, resp)
	if out["phone"] != "+8613812345678" || out["debugCode"] == "" {
		t.Fatalf("unexpected response %#v", out)
	}
}

func TestPhoneOTPVerifyCreatesSessionCookie(t *testing.T) {
	withRPC(t, &fakeRPC{fn: func(route, name string, payload map[string]any, auth string) (any, error) {
		if route != routeRW || name != "auth_otp_consume_provider" {
			t.Fatalf("unexpected rpc %s %s", route, name)
		}
		if payload["p_provider"] != "phone_otp" || payload["p_target"] != "phone:+8613812345678" {
			t.Fatalf("bad payload %#v", payload)
		}
		for _, key := range []string{"p_code_hash", "p_session_token_hash", "p_device_key"} {
			if payload[key] == "" {
				t.Fatalf("missing %s in %#v", key, payload)
			}
		}
		return map[string]any{
			"authenticated": true,
			"identity": map[string]any{
				"subject":       "re8ch:user:2",
				"issuer":        "https://api.re8ch.com/auth",
				"email":         "phone-13812345678@phone.re8ch.local",
				"emailVerified": true,
				"phone":         "+8613812345678",
				"provider":      "phone_otp",
				"sessionId":     "12",
				"deviceId":      "23",
				"expiresAt":     time.Now().Add(time.Hour).Format(time.RFC3339),
			},
		}, nil
	}})
	body := []byte(`{"phone":"+86 13812345678","code":"123456","service":"image"}`)
	resp := route(&testEvent{method: "POST", path: "/auth/phone/verify", body: body, headers: map[string]string{"User-Agent": "test"}})
	if resp.StatusCode != 200 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
	if !strings.Contains(fmt.Sprint(resp.Headers["Set-Cookie"]), cookieName+"=") {
		t.Fatalf("missing session cookie: %#v", resp.Headers)
	}
	out := bodyMap(t, resp)
	identity := out["identity"].(map[string]any)
	if identity["provider"] != "phone_otp" || identity["phone"] != "+8613812345678" {
		t.Fatalf("identity = %#v", identity)
	}
}

func TestInternationalPhoneNormalization(t *testing.T) {
	for _, input := range []string{"+1 415 555 2671", "0014155552671"} {
		got, err := normalizePhone(input)
		if err != nil || got != "+14155552671" {
			t.Fatalf("normalizePhone(%q) = %q, %v", input, got, err)
		}
	}
	for _, input := range []string{"4155552671", "+01234", "+1abc", "+1234567890123456"} {
		if _, err := normalizePhone(input); err == nil {
			t.Fatalf("normalizePhone(%q) accepted invalid number", input)
		}
	}
}

func TestAccountMergeRequiresTrustedOriginAndTwoSessions(t *testing.T) {
	f := &fakeRPC{fn: func(route, name string, payload map[string]any, _ string) (any, error) {
		if route != routeRW || name != "auth_account_merge_complete" {
			t.Fatalf("unexpected rpc %s %s", route, name)
		}
		if payload["p_source_token_hash"] != sha256Hex("source-session") || payload["p_merge_token_hash"] != sha256Hex("merge-code") {
			t.Fatalf("bad merge payload %#v", payload)
		}
		return map[string]any{"merged": true}, nil
	}}
	withRPC(t, f)
	base := &testEvent{method: "POST", path: "/auth/account/merge/complete", body: []byte(`{"code":"merge-code"}`), headers: map[string]string{"Cookie": cookieName + "=source-session", "Origin": "https://re8ch.com"}}
	if resp := route(base); resp.StatusCode != 200 {
		t.Fatalf("merge status %d body=%s", resp.StatusCode, resp.Body)
	}
	base.headers["Origin"] = "https://evil.example"
	if resp := route(base); resp.StatusCode != 403 {
		t.Fatalf("untrusted origin status %d", resp.StatusCode)
	}
	if len(f.calls) != 1 {
		t.Fatalf("unexpected RPC calls: %d", len(f.calls))
	}
}

func TestPasswordLoginCreatesSharedSession(t *testing.T) {
	passwordHash, err := hashPassword("secret123")
	if err != nil {
		t.Fatal(err)
	}
	withRPC(t, &fakeRPC{fn: func(route, name string, payload map[string]any, auth string) (any, error) {
		if route != routeRW {
			t.Fatalf("unexpected rpc %s %s", route, name)
		}
		switch name {
		case "auth_password_identity_get":
			if payload["p_email"] != "user@example.com" {
				t.Fatalf("bad lookup payload %#v", payload)
			}
			return map[string]any{"userId": float64(9), "email": "user@example.com", "passwordHash": passwordHash}, nil
		case "auth_password_login_verified":
			if payload["p_user_id"] != float64(9) || payload["p_service"] != "anycam" {
				t.Fatalf("bad login payload %#v", payload)
			}
			if payload["p_session_token_hash"] == "" {
				t.Fatal("missing session token hash")
			}
			return map[string]any{
				"identity": map[string]any{
					"subject":       "re8ch:user:9",
					"issuer":        "https://api.re8ch.com/auth",
					"email":         "user@example.com",
					"emailVerified": true,
					"provider":      "password",
					"groups":        []any{},
					"sessionId":     "sess-9",
					"deviceId":      "dev-9",
					"expiresAt":     time.Now().Add(time.Hour).Format(time.RFC3339),
				},
			}, nil
		default:
			t.Fatalf("unexpected rpc %s", name)
		}
		return nil, fmt.Errorf("unexpected rpc")
	}})
	body := []byte(`{"email":"User@Example.com","password":"secret123","service":"anycam"}`)
	resp := route(&testEvent{method: "POST", path: "/auth/password/login", body: body, headers: map[string]string{"User-Agent": "test"}})
	if resp.StatusCode != 200 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
	if !strings.Contains(fmt.Sprint(resp.Headers["Set-Cookie"]), cookieName+"=") {
		t.Fatalf("missing session cookie: %#v", resp.Headers)
	}
	out := bodyMap(t, resp)
	identity := out["identity"].(map[string]any)
	if identity["provider"] != "password" || identity["email"] != "user@example.com" {
		t.Fatalf("identity = %#v", identity)
	}
}

func TestPasswordRegisterStoresBcryptHash(t *testing.T) {
	withRPC(t, &fakeRPC{fn: func(route, name string, payload map[string]any, auth string) (any, error) {
		if route != routeRW || name != "auth_password_set" {
			t.Fatalf("unexpected rpc %s %s", route, name)
		}
		if payload["p_email"] != "user@example.com" || payload["p_name"] != "User" {
			t.Fatalf("bad payload %#v", payload)
		}
		hash := fmt.Sprint(payload["p_password_hash"])
		if !strings.HasPrefix(hash, "$2") || !verifyPassword("secret123", hash) {
			t.Fatalf("bad bcrypt hash %#v", hash)
		}
		return map[string]any{"id": float64(10), "email": "user@example.com", "name": "User"}, nil
	}})
	body := []byte(`{"email":"User@Example.com","password":"secret123","name":"User"}`)
	resp := route(&testEvent{method: "POST", path: "/auth/password/register", body: body})
	if resp.StatusCode != 201 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
}

func TestReservedProviderReturnsNotImplemented(t *testing.T) {
	resp := route(&testEvent{method: "GET", path: "/auth/start?provider=wechat&service=image"})
	if resp.StatusCode != 501 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
}

func TestStartWithoutProviderServesOTPPageWithPhoneAndRelogin(t *testing.T) {
	resp := route(&testEvent{method: "GET", path: "/auth/start?service=image&return_to=/en/%23registry-control"})
	if resp.StatusCode != 200 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
	if !strings.Contains(resp.ContentType, "text/html") {
		t.Fatalf("content type = %q", resp.ContentType)
	}
	body := string(resp.Body)
	for _, want := range []string{"密码登录", "邮箱验证码", "手机验证码", "重新登录", `"basePath":"/auth"`} {
		if !strings.Contains(body, want) {
			t.Fatalf("expected %q in page body: %s", want, body)
		}
	}
	if !strings.Contains(body, "/password/login") || !strings.Contains(body, "/phone/start") || !strings.Contains(body, "/phone/verify") {
		t.Fatalf("unexpected page body: %s", body)
	}
}

func TestStartWithoutProviderPreservesAPIAuthPrefix(t *testing.T) {
	resp := route(&testEvent{method: "GET", path: "/api/auth/start?service=image&return_to=/en/%23registry-control"})
	if resp.StatusCode != 200 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
	if !strings.Contains(string(resp.Body), `"basePath":"/api/auth"`) {
		t.Fatalf("expected api auth base path in body: %s", resp.Body)
	}
}

func TestStartWithoutProviderPreservesCodexService(t *testing.T) {
	resp := route(&testEvent{
		method: "GET",
		path:   "/auth/start?service=codex&return_to=https%3A%2F%2Fapi-shanghai217.re8ch.com%2Fcodex-console%2F",
	})
	if resp.StatusCode != 200 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
	body := string(resp.Body)
	if !strings.Contains(body, `"service":"codex"`) {
		t.Fatalf("expected codex service in page body: %s", body)
	}
	if !strings.Contains(body, `"returnTo":"https://api-shanghai217.re8ch.com/codex-console/"`) {
		t.Fatalf("expected codex return URL in page body: %s", body)
	}
}

func TestGoogleStartRequiresConfiguration(t *testing.T) {
	oldID, oldSecret := googleClientID, googleClientSecret
	googleClientID, googleClientSecret = "", ""
	defer func() { googleClientID, googleClientSecret = oldID, oldSecret }()
	resp := route(&testEvent{method: "GET", path: "/auth/start?provider=google&service=image"})
	if resp.StatusCode != 503 {
		t.Fatalf("status = %d body=%s", resp.StatusCode, resp.Body)
	}
}
