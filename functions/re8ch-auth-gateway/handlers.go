package main

import (
	"net/url"
	"strings"

	nuclio "github.com/nuclio/nuclio-sdk-go"

	"re8ch/pkg/funcmetrics"
)

func trustedAccountOrigin(event nuclio.Event) bool {
	origin := event.GetHeaderString("Origin")
	parsed, err := url.Parse(origin)
	if err != nil || parsed.Scheme != "https" || parsed.Path != "" || parsed.RawQuery != "" {
		return false
	}
	for _, allowed := range strings.Split(env("AUTH_ACCOUNT_ORIGINS", "https://re8ch.com,https://api.re8ch.com"), ",") {
		if origin == strings.TrimSpace(allowed) {
			return true
		}
	}
	return false
}

func mergeStart(event nuclio.Event) nuclio.Response {
	if !trustedAccountOrigin(event) {
		return errorResp(403, "invalid_origin", "Trusted account origin required", originOf(event))
	}
	token := sessionFromEvent(event)
	if token == "" {
		return errorResp(401, "unauthorized", "Sign in required", originOf(event))
	}
	code := randomToken(32)
	out, err := rpcMap(routeRW, "auth_account_merge_start", map[string]any{"p_token_hash": sha256Hex(token), "p_merge_token_hash": sha256Hex(code)})
	if err != nil {
		return errorResp(400, "merge_start_failed", "Cannot start account merge", originOf(event))
	}
	return jsonResp(201, map[string]any{"code": code, "expiresAt": out["expiresAt"]}, originOf(event))
}

func mergeComplete(event nuclio.Event) nuclio.Response {
	if !trustedAccountOrigin(event) {
		return errorResp(403, "invalid_origin", "Trusted account origin required", originOf(event))
	}
	token, code := sessionFromEvent(event), strings.TrimSpace(asString(parseBody(event)["code"]))
	if token == "" || code == "" {
		return errorResp(401, "unauthorized", "Two active accounts are required", originOf(event))
	}
	out, err := rpcMap(routeRW, "auth_account_merge_complete", map[string]any{"p_source_token_hash": sha256Hex(token), "p_merge_token_hash": sha256Hex(code)})
	if err != nil {
		return errorResp(400, "merge_failed", "Merge could not be completed", originOf(event))
	}
	return jsonResp(200, out, originOf(event), clearCookie(cookieName))
}

func setDefaultTenant(event nuclio.Event) nuclio.Response {
	if !trustedAccountOrigin(event) {
		return errorResp(403, "invalid_origin", "Trusted account origin required", originOf(event))
	}
	token := sessionFromEvent(event)
	tenant := strings.TrimSpace(asString(parseBody(event)["tenantRef"]))
	if token == "" || tenant == "" {
		return errorResp(400, "invalid_request", "Session and tenant are required", originOf(event))
	}
	out, err := rpcMap(routeRW, "auth_default_tenant_set", map[string]any{"p_token_hash": sha256Hex(token), "p_tenant_ref": tenant})
	if err != nil {
		return errorResp(403, "tenant_forbidden", "Not a member of tenant", originOf(event))
	}
	return jsonResp(200, out, originOf(event))
}

func me(event nuclio.Event) nuclio.Response {
	id, _, err := verifySessionToken(sessionFromEvent(event))
	if err != nil {
		return jsonResp(200, map[string]any{"identity": nil}, originOf(event))
	}
	return jsonResp(200, map[string]any{"identity": id}, originOf(event))
}

func verifyInternal(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	if internalToken == "" || event.GetHeaderString("Authorization") != "Bearer "+internalToken {
		return errorResp(403, "forbidden", "Internal token required", origin)
	}
	token := sessionFromEvent(event)
	if len(event.GetBody()) > 0 {
		body := parseBody(event)
		if bodyCookie := asString(body["cookie"]); bodyCookie != "" {
			token = readCookie(bodyCookie, cookieName)
		}
		if bodyToken := asString(body["token"]); bodyToken != "" {
			token = bodyToken
		}
	}
	id, raw, err := verifySessionToken(token)
	if err != nil {
		return errorResp(401, "unauthorized", "No active SSO session", origin)
	}
	return jsonResp(200, map[string]any{"authenticated": true, "identity": id, "session": raw["session"]}, origin)
}

func logout(event nuclio.Event) nuclio.Response {
	if token := sessionFromEvent(event); token != "" {
		_, _ = rpcMap(routeRW, "auth_session_revoke", map[string]any{"p_token_hash": sha256Hex(token)})
	}
	return jsonResp(200, map[string]any{"ok": true}, originOf(event), clearCookie(cookieName), clearCookie(stateCookieName))
}

func listSessions(event nuclio.Event) nuclio.Response {
	token := sessionFromEvent(event)
	out, err := rpcMap(routeRO, "auth_sessions_list", map[string]any{"p_token_hash": sha256Hex(token)})
	if err != nil {
		return errorResp(401, "unauthorized", "Sign in required", originOf(event))
	}
	return jsonResp(200, map[string]any{"sessions": asArray(out["sessions"])}, originOf(event))
}

func revokeSession(event nuclio.Event, path string) nuclio.Response {
	id := strings.Trim(strings.TrimSuffix(strings.TrimPrefix(path, "/sessions/"), "/revoke"), "/")
	if id == "" {
		return errorResp(404, "not_found", "Unknown session route", originOf(event))
	}
	token := sessionFromEvent(event)
	out, err := rpcMap(routeRW, "auth_session_revoke_by_id", map[string]any{"p_token_hash": sha256Hex(token), "p_session_id": id})
	if err != nil {
		return errorResp(400, "revoke_failed", err.Error(), originOf(event))
	}
	return jsonResp(200, out, originOf(event))
}

func organizationMembers(event nuclio.Event, path string) nuclio.Response {
	origin := originOf(event)
	tenantRef := strings.Trim(strings.TrimSuffix(strings.TrimPrefix(path, "/organizations/"), "/members"), "/")
	if tenantRef == "" || strings.Contains(tenantRef, "/") {
		return errorResp(404, "not_found", "Unknown organization route", origin)
	}
	token := sessionFromEvent(event)
	if token == "" {
		return errorResp(401, "unauthorized", "Sign in required", origin)
	}
	if strings.ToUpper(event.GetMethod()) == "GET" {
		out, err := rpcMap(routeRO, "auth_organization_members", map[string]any{"p_token_hash": sha256Hex(token), "p_tenant_ref": tenantRef})
		if err != nil {
			return errorResp(403, "forbidden", "Organization membership required", origin)
		}
		return jsonResp(200, out, origin)
	}
	body := parseBody(event)
	role := asString(body["role"])
	if role == "" {
		role = "member"
	}
	out, err := rpcMap(routeRW, "auth_organization_member_add", map[string]any{
		"p_actor_token_hash": sha256Hex(token), "p_tenant_ref": tenantRef,
		"p_member_subject": asString(body["subject"]), "p_role": role,
	})
	if err != nil {
		return errorResp(403, "member_add_failed", "Organization admin role required", origin)
	}
	return jsonResp(200, out, origin)
}

func customer(event nuclio.Event, path string) nuclio.Response {
	id, _, err := verifySessionToken(sessionFromEvent(event))
	if err != nil {
		return errorResp(401, "unauthorized", "Sign in required", originOf(event))
	}
	switch path {
	case "/customer/me":
		return jsonResp(200, map[string]any{"identity": id}, originOf(event))
	case "/customer/orders":
		return jsonResp(200, map[string]any{"orders": []any{}}, originOf(event))
	case "/customer/tickets":
		if strings.ToUpper(event.GetMethod()) == "POST" {
			return jsonResp(202, map[string]any{"ticket": map[string]any{"status": "queued"}}, originOf(event))
		}
		return jsonResp(200, map[string]any{"tickets": []any{}}, originOf(event))
	case "/customer/entitlements":
		return jsonResp(200, map[string]any{"entitlements": []any{}}, originOf(event))
	default:
		return errorResp(404, "not_found", "Unknown customer route", originOf(event))
	}
}

func route(event nuclio.Event) nuclio.Response {
	method := strings.ToUpper(event.GetMethod())
	origin := originOf(event)
	if method == "OPTIONS" {
		return jsonResp(204, map[string]any{}, origin)
	}
	path := requestPath(event)
	if known, allowed, allow := identityOpenAPIMethodAllowed(path, method); known && !allowed {
		response := errorResp(405, "method_not_allowed", "Method not allowed", origin)
		response.Headers["Allow"] = allow
		return response
	}
	switch {
	case method == "GET" && path == "/v2/openapi.yaml":
		return identityOpenAPIResponse(origin)
	case strings.HasPrefix(path, "/v2/cimd/"):
		return cimdRoute(event, path)
	case method == "GET" && (path == "/healthz" || path == "/api/healthz"):
		return jsonResp(200, map[string]any{"ok": true, "service": "re8ch-auth-gateway"}, origin)
	case method == "GET" && path == "/.well-known/openid-configuration":
		return oidcDiscovery(event)
	case method == "GET" && path == "/jwks":
		return oidcJWKS(event)
	case method == "GET" && path == "/authorize":
		return oidcAuthorize(event)
	case method == "POST" && path == "/token":
		return oidcToken(event)
	case method == "GET" && path == "/userinfo":
		return oidcUserInfo(event)
	case method == "GET" && path == "/start":
		return startLogin(event)
	case method == "POST" && path == "/otp/start":
		return startEmailOTP(event)
	case method == "POST" && path == "/otp/verify":
		return verifyEmailOTP(event)
	case method == "POST" && path == "/phone/start":
		return startPhoneOTP(event)
	case method == "POST" && path == "/phone/verify":
		return verifyPhoneOTP(event)
	case method == "POST" && (path == "/native/wechat" || path == "/native/alipay"):
		return nativeMiniProgramLogin(event, strings.TrimPrefix(path, "/native/"))
	case method == "POST" && (path == "/password/register" || path == "/register"):
		return passwordRegister(event)
	case method == "POST" && (path == "/password/login" || path == "/login"):
		return passwordLogin(event)
	case (method == "GET" || method == "POST") && strings.HasPrefix(path, "/callback"):
		providerName, err := ensureProviderName(path)
		if err != nil {
			return errorResp(400, "missing_provider", err.Error(), origin)
		}
		return dispatchProviderCallback(event, providerName)
	case method == "POST" && path == "/logout":
		return logout(event)
	case method == "POST" && path == "/account/merge/start":
		return mergeStart(event)
	case method == "POST" && path == "/account/merge/complete":
		return mergeComplete(event)
	case method == "POST" && path == "/account/default-tenant":
		return setDefaultTenant(event)
	case method == "GET" && path == "/me":
		return me(event)
	case method == "POST" && path == "/v2/avatar/upload":
		return v2AvatarUpload(event)
	case method == "POST" && path == "/v2/send-email-hook":
		return v2SendEmailHook(event)
	case method == "POST" && path == "/v2/send-sms-hook":
		return v2SendSMSHook(event)
	case method == "POST" && path == "/v2/session/handoff":
		return v2SessionHandoff(event)
	case method == "POST" && path == "/v2/platform/code":
		return v2PlatformCode(event)
	case method == "POST" && path == "/v2/platform/complete":
		return v2PlatformComplete(event)
	case method == "GET" && path == "/v2/platform/providers":
		return v2PlatformProviders(event)
	case method == "GET" && strings.HasPrefix(path, "/v2/platform/start/"):
		return v2MetaStart(event, strings.TrimPrefix(path, "/v2/platform/start/"))
	case method == "GET" && strings.HasPrefix(path, "/v2/platform/callback/"):
		return v2MetaCallback(event, strings.TrimPrefix(path, "/v2/platform/callback/"))
	case strings.HasPrefix(path, "/v2/privacy/"):
		return v2Privacy(event, path)
	case method == "POST" && path == "/v2/agent-session/key/enrollment":
		return agentKeyEnrollment(event)
	case method == "POST" && (path == "/v2/agent-session/key/challenge" || path == "/v2/agent-session/key/login"):
		return agentKeyLogin(event, path)
	case method == "POST" && strings.HasPrefix(path, "/v2/node/"):
		return nodeKey(event, strings.TrimPrefix(path, "/v2/node/"))
	case method == "POST" && path == "/v2/agent-session/authorize":
		return v2ManagedAdminAgentSession(event)
	case method == "POST" && path == "/v2/agent-session/independent-bootstrap":
		return agentSessionBootstrap(event, true)
	case method == "POST" && path == "/v2/agent-session/bootstrap":
		return v2AgentSessionBootstrap(event)
	case path == "/v2/users" || strings.HasPrefix(path, "/v2/users/"):
		return v2Users(event, path)
	case path == "/v2/organizations" || strings.HasPrefix(path, "/v2/organizations/"):
		return v2Organizations(event, path)
	case method == "GET" && path == "/v2/platform/session":
		return v2PlatformSession(event)
	case method == "GET" && path == "/v2/me":
		return v2Me(event)
	case method == "GET" && path == "/v2/catalog-context":
		return v2CatalogContext(event)
	case method == "GET" && strings.HasPrefix(path, "/v2/start/"):
		return v2Start(event, strings.TrimPrefix(path, "/v2/start/"))
	case method == "GET" && path == "/v2/callback":
		return v2Callback(event)
	case method == "POST" && path == "/v2/refresh":
		return v2Refresh(event)
	case method == "POST" && path == "/v2/logout":
		return v2Logout(event)
	case method == "GET" && path == "/sessions":
		return listSessions(event)
	case method == "POST" && strings.HasPrefix(path, "/sessions/") && strings.HasSuffix(path, "/revoke"):
		return revokeSession(event, path)
	case (method == "GET" || method == "POST") && strings.HasPrefix(path, "/organizations/") && strings.HasSuffix(path, "/members"):
		return organizationMembers(event, path)
	case method == "POST" && path == "/internal/session/verify":
		return verifyInternal(event)
	case strings.HasPrefix(path, "/customer/"):
		return customer(event, path)
	default:
		return errorResp(404, "not_found", "Unknown auth route", origin)
	}
}

func Handler(context *nuclio.Context, event nuclio.Event) (result interface{}, err error) {
	if metricsResp, ok := funcmetrics.MaybeMetrics("re8ch-auth-gateway", event); ok {
		return metricsResp, nil
	}
	invocation := funcmetrics.Start("re8ch-auth-gateway", event)
	defer func() {
		if recovered := recover(); recovered != nil {
			invocation.Finish(result, err, recovered)
			panic(recovered)
		}
		invocation.Finish(result, err, nil)
	}()
	return route(event), nil
}
