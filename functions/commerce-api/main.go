package main

import (
	"bytes"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
	"re8ch/pkg/pgrstjwt"
	"re8ch/pkg/wechatpayx"
)

var client = &http.Client{Timeout: 20 * time.Second}

const billingRuntimeRole = "billing_commerce_runtime"

func env(k, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(k)); v != "" {
		return v
	}
	return fallback
}
func wechatConfig() wechatpayx.Config {
	return wechatpayx.Config{
		Enabled: true, MchID: env("WX_PAY_MCH_ID", ""), AppID: env("WX_PAY_APP_ID", ""),
		SerialNo: env("WX_PAY_SERIAL_NO", ""), PrivateKey: env("WX_PAY_PRIVATE_KEY", ""),
		APIV3Key: env("WX_PAY_API_V3_KEY", ""), PlatformPublicKey: env("WX_PAY_PLATFORM_PUBLIC_KEY", ""),
		PlatformSerialNo: env("WX_PAY_PLATFORM_SERIAL_NO", ""), Gateway: "https://api.mch.weixin.qq.com",
		NotifyURL: env("WX_PAY_NOTIFY_URL", "https://api.re8ch.com/commerce/v1/webhooks/wechat"),
	}
}

func wechatMiniConfig() wechatpayx.Config {
	cfg := wechatConfig()
	cfg.AppID = env("WECHAT_MINI_APP_ID", "")
	return cfg
}

func configuredPayAppID(appID string) bool {
	if appID == "" {
		return false
	}
	return appID == env("WX_PAY_APP_ID", "") || appID == env("WECHAT_MINI_APP_ID", "")
}

func Handler(_ *nuclio.Context, event nuclio.Event) (interface{}, error) { return route(event), nil }

func response(status int, body any, origin string) nuclio.Response {
	raw, _ := json.Marshal(body)
	headers := map[string]interface{}{"Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store"}
	if origin == "https://auth.re8ch.com" {
		headers["Access-Control-Allow-Origin"] = origin
		headers["Vary"] = "Origin"
		headers["Access-Control-Allow-Headers"] = "Authorization,Content-Type,Idempotency-Key"
		headers["Access-Control-Allow-Methods"] = "GET,POST,PUT,OPTIONS"
	}
	return nuclio.Response{StatusCode: status, ContentType: "application/json", Headers: headers, Body: raw}
}

type identity struct {
	Subject string   `json:"subject"`
	Groups  []string `json:"groups"`
}

type catalogIdentityContext struct {
	UserID          string `json:"userId"`
	ActiveTenantRef string `json:"activeTenantRef"`
	Memberships     []struct {
		TenantRef string `json:"tenantRef"`
		Status    string `json:"status"`
		Role      string `json:"role"`
	} `json:"memberships"`
}

func authenticate(event nuclio.Event) (identity, error) {
	return authenticateHeaders(event.GetHeaderString("Authorization"), event.GetHeaderString("Cookie"))
}

func authenticateHeaders(bearer, cookie string) (identity, error) {
	endpoint := "/me"
	if strings.HasPrefix(bearer, "Bearer ") {
		endpoint = "/v2/me"
	}
	req, _ := http.NewRequest("GET", env("RE8CH_AUTH_BASE_URL", "https://api.re8ch.com/auth")+endpoint, nil)
	req.Header.Set("Authorization", bearer)
	req.Header.Set("Cookie", cookie)
	res, err := client.Do(req)
	if err != nil {
		return identity{}, err
	}
	defer res.Body.Close()
	var result struct {
		Identity *identity `json:"identity"`
	}
	if res.StatusCode != 200 || json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&result) != nil || result.Identity == nil || result.Identity.Subject == "" {
		return identity{}, errors.New("unauthorized")
	}
	// The commerce database uses the canonical GoTrue UUID, never a legacy
	// product-local numeric or prefixed account identifier.
	value := strings.ReplaceAll(result.Identity.Subject, "-", "")
	if len(value) != 32 {
		return identity{}, errors.New("invalid GoTrue subject")
	}
	if _, err := hex.DecodeString(value); err != nil {
		return identity{}, errors.New("invalid GoTrue subject")
	}
	return *result.Identity, nil
}

func activeTenant(event nuclio.Event, subject string) (string, error) {
	return activeTenantHeaders(event.GetHeaderString("Authorization"), event.GetHeaderString("Cookie"), subject)
}

func activeTenantHeaders(bearer, cookie, subject string) (string, error) {
	return resolveTenant(bearer, cookie, subject, false)
}

var (
	errCatalogUnavailable = errors.New("catalog identity context unavailable")
	errCatalogSelection   = errors.New("active organization required")
	errCatalogSession     = errors.New("catalog session rejected")
)

func resolveTenant(bearer, cookie, subject string, manage bool) (string, error) {
	base := strings.TrimSuffix(env("RE8CH_AUTH_BASE_URL", "https://api.re8ch.com/auth"), "/")
	req, _ := http.NewRequest("GET", base+"/v2/catalog-context", nil)
	req.Header.Set("Authorization", bearer)
	req.Header.Set("Cookie", cookie)
	res, err := client.Do(req)
	if err != nil {
		return "", errCatalogUnavailable
	}
	defer res.Body.Close()
	switch res.StatusCode {
	case http.StatusUnauthorized:
		return "", errCatalogSession
	case http.StatusConflict:
		return "", errCatalogSelection
	case http.StatusForbidden:
		return "", errors.New("catalog context forbidden")
	}
	var ctx catalogIdentityContext
	if res.StatusCode != http.StatusOK || json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&ctx) != nil ||
		ctx.UserID != subject || ctx.ActiveTenantRef == "" {
		return "", errCatalogUnavailable
	}
	for _, membership := range ctx.Memberships {
		if membership.TenantRef == ctx.ActiveTenantRef && membership.Status == "active" {
			if manage && (ctx.ActiveTenantRef == "admin" || (membership.Role != "owner" && membership.Role != "admin")) {
				return "", errors.New("tenant manager required")
			}
			return ctx.ActiveTenantRef, nil
		}
	}
	return "", errors.New("active tenant membership required")
}
func rpc(name string, body any, readOnly bool) (map[string]any, error) {
	base := env("COMMERCE_RW_URL", "https://db-rw.re8ch.com/commerce")
	if readOnly {
		base = env("COMMERCE_RO_URL", "https://db-ro.re8ch.com/commerce")
	}
	secret := env("COMMERCE_JWT_SECRET", "")
	if secret == "" {
		return nil, errors.New("commerce JWT missing")
	}
	token, err := pgrstjwt.Sign(secret, pgrstjwt.Claims{Role: billingRuntimeRole, Service: "commerce", Issuer: "https://api.re8ch.com/commerce", Audience: "commerce", TTL: 2 * time.Minute})
	if err != nil {
		return nil, err
	}
	raw, _ := json.Marshal(body)
	req, _ := http.NewRequest("POST", strings.TrimRight(base, "/")+"/rpc/"+name, bytes.NewReader(raw))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept-Profile", "commerce_api")
	req.Header.Set("Content-Profile", "commerce_api")
	res, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	data, _ := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if res.StatusCode < 200 || res.StatusCode >= 300 {
		return nil, fmt.Errorf("commerce RPC %s status %d", name, res.StatusCode)
	}
	if len(data) == 0 || string(data) == "null" {
		return map[string]any{}, nil
	}
	var out map[string]any
	if err = json.Unmarshal(data, &out); err != nil {
		return nil, err
	}
	return out, nil
}
func rpcArray(name string, body any, readOnly bool) ([]any, error) {
	base := env("COMMERCE_RW_URL", "https://db-rw.re8ch.com/commerce")
	if readOnly {
		base = env("COMMERCE_RO_URL", "https://db-ro.re8ch.com/commerce")
	}
	secret := env("COMMERCE_JWT_SECRET", "")
	if secret == "" {
		return nil, errors.New("commerce JWT missing")
	}
	token, err := pgrstjwt.Sign(secret, pgrstjwt.Claims{Role: billingRuntimeRole, Service: "commerce", Issuer: "https://api.re8ch.com/commerce", Audience: "commerce", TTL: 2 * time.Minute})
	if err != nil {
		return nil, err
	}
	raw, _ := json.Marshal(body)
	req, _ := http.NewRequest("POST", strings.TrimRight(base, "/")+"/rpc/"+name, bytes.NewReader(raw))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept-Profile", "commerce_api")
	req.Header.Set("Content-Profile", "commerce_api")
	res, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	data, _ := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if res.StatusCode != 200 {
		return nil, fmt.Errorf("commerce RPC %s status %d", name, res.StatusCode)
	}
	var out []any
	err = json.Unmarshal(data, &out)
	return out, err
}
func str(v any) string { s, _ := v.(string); return s }

func memberOf(id identity, group string) bool {
	for _, candidate := range id.Groups {
		if candidate == group {
			return true
		}
	}
	return false
}

func paymentChannelEnabled(channel string) (bool, error) {
	if env("COMMERCE_PAYMENT_EMERGENCY_DISABLED", "false") == "true" {
		return false, nil
	}
	out, err := rpc("payment_channel_get", map[string]any{"p_channel": channel}, false)
	if err != nil {
		return false, err
	}
	enabled, _ := out["enabled"].(bool)
	return enabled, nil
}

func route(event nuclio.Event) nuclio.Response {
	origin := event.GetHeaderString("Origin")
	method := strings.ToUpper(event.GetMethod())
	path := event.GetPath()
	if i := strings.Index(path, "/commerce/"); i >= 0 {
		path = path[i+len("/commerce"):]
	}
	if method == "OPTIONS" {
		return response(204, map[string]any{}, origin)
	}
	if known, allowed, allow := commerceOpenAPIMethodAllowed(path, method); known && !allowed {
		result := response(405, map[string]any{"error": "method_not_allowed"}, origin)
		result.Headers["Allow"] = allow
		return result
	}
	if method == "GET" && path == "/v1/openapi.yaml" {
		return commerceOpenAPIResponse(origin)
	}
	if method == "GET" && (path == "/healthz" || path == "/v1/healthz") {
		return response(200, map[string]any{"ok": true}, origin)
	}
	if method == "GET" && path == "/v1/readyz" {
		if _, err := rpcArray("catalog_list", map[string]any{}, true); err != nil {
			return response(503, map[string]any{"error": "commerce_unavailable"}, origin)
		}
		return response(200, map[string]any{"ok": true}, origin)
	}
	if method == "POST" && path == "/v1/webhooks/wechat" {
		return webhook(event)
	}
	if method == "POST" && path == "/v1/internal/reconcile" {
		return reconcile(event)
	}
	if method == "GET" && path == "/v1/catalog" {
		items, err := rpcArray("catalog_list", map[string]any{}, true)
		if err != nil {
			return response(503, map[string]any{"error": "commerce_unavailable"}, origin)
		}
		return response(200, map[string]any{"items": items}, origin)
	}
	if path == catalogPath || path == mcpPath {
		return catalogRoute(event, path, origin)
	}
	id, err := authenticate(event)
	if err != nil {
		return response(401, map[string]any{"error": "unauthorized"}, origin)
	}
	switch {
	case method == "GET" && path == "/v1/services":
		items, err := rpcArray("service_catalog_list", map[string]any{}, true)
		if err != nil {
			return response(503, map[string]any{"error": "commerce_unavailable"}, origin)
		}
		return response(200, map[string]any{"items": items}, origin)
	case method == "POST" && path == "/v1/service-orders":
		return createServiceOrder(event, id, origin, false)
	case method == "POST" && path == "/v1/mini/service-orders":
		return createServiceOrder(event, id, origin, true)
	case method == "GET" && path == "/v1/admin/channels":
		if !memberOf(id, "re8ch:payments-admins") {
			return response(403, map[string]any{"error": "forbidden"}, origin)
		}
		items, err := rpcArray("payment_channel_list", map[string]any{}, false)
		if err != nil {
			return response(503, map[string]any{"error": "commerce_unavailable"}, origin)
		}
		return response(200, map[string]any{"items": items}, origin)
	case method == "PUT" && strings.HasPrefix(path, "/v1/admin/channels/"):
		if !memberOf(id, "re8ch:payments-admins") {
			return response(403, map[string]any{"error": "forbidden"}, origin)
		}
		channel := strings.TrimPrefix(path, "/v1/admin/channels/")
		if channel != "native" && channel != "jsapi" {
			return response(404, map[string]any{"error": "channel_not_found"}, origin)
		}
		var input struct {
			Enabled         *bool  `json:"enabled"`
			Reason          string `json:"reason"`
			ExpectedVersion *int64 `json:"expected_version"`
		}
		if len(event.GetBody()) > 4096 || json.Unmarshal(event.GetBody(), &input) != nil ||
			input.Enabled == nil || strings.TrimSpace(input.Reason) == "" || len(input.Reason) > 500 {
			return response(400, map[string]any{"error": "invalid_channel_change"}, origin)
		}
		out, err := rpc("payment_channel_set", map[string]any{"p_channel": channel,
			"p_enabled": *input.Enabled, "p_actor": id.Subject, "p_reason": input.Reason,
			"p_expected_version": input.ExpectedVersion}, false)
		if err != nil {
			return response(409, map[string]any{"error": "channel_change_conflict"}, origin)
		}
		return response(200, out, origin)
	case method == "POST" && path == "/v1/admin/catalog":
		if !memberOf(id, "re8ch:pricing-admins") {
			return response(403, map[string]any{"error": "forbidden"}, origin)
		}
		var input struct {
			SKU         string `json:"sku"`
			Name        string `json:"name"`
			AmountMinor int64  `json:"amount_minor"`
			Credits     int64  `json:"credits"`
		}
		if json.Unmarshal(event.GetBody(), &input) != nil || input.AmountMinor <= 0 || input.Credits <= 0 {
			return response(400, map[string]any{"error": "invalid_product"}, origin)
		}
		out, err := rpc("catalog_publish", map[string]any{"p_sku": input.SKU, "p_name": input.Name, "p_amount_minor": input.AmountMinor, "p_credits": input.Credits}, false)
		if err != nil {
			return response(400, map[string]any{"error": "publish_failed"}, origin)
		}
		return response(201, out, origin)
	case method == "GET" && path == "/v1/wallet":
		out, err := rpc("wallet_get", map[string]any{"p_subject": id.Subject}, true)
		if err != nil {
			return response(503, map[string]any{"error": "commerce_unavailable"}, origin)
		}
		return response(200, out, origin)
	case method == "POST" && path == "/v1/orders":
		return response(410, map[string]any{"error": "cash_exchange_requires_funds_pool"}, origin)
	case method == "POST" && path == "/v1/mini/orders":
		return response(410, map[string]any{"error": "cash_exchange_requires_funds_pool"}, origin)
	case method == "GET" && path == "/v1/orders":
		items, err := rpcArray("order_list", map[string]any{"p_subject": id.Subject}, true)
		if err != nil {
			return response(503, map[string]any{"error": "commerce_unavailable"}, origin)
		}
		return response(200, map[string]any{"items": items}, origin)
	case method == "GET" && strings.HasPrefix(path, "/v1/orders/"):
		out, err := rpc("order_get", map[string]any{"p_subject": id.Subject, "p_order_id": strings.TrimPrefix(path, "/v1/orders/")}, true)
		if err != nil || len(out) == 0 {
			return response(404, map[string]any{"error": "order_not_found"}, origin)
		}
		return response(200, out, origin)
	default:
		return response(404, map[string]any{"error": "not_found"}, origin)
	}
}

func exchangeMiniCode(code string) (string, error) {
	appID := env("WECHAT_MINI_APP_ID", "")
	secret := env("WECHAT_MINI_APP_SECRET", "")
	if appID == "" || secret == "" {
		return "", errors.New("WeChat mini-program merchant AppID is not configured")
	}
	query := url.Values{"appid": {appID}, "secret": {secret}, "js_code": {code}, "grant_type": {"authorization_code"}}
	res, err := client.Get("https://api.weixin.qq.com/sns/jscode2session?" + query.Encode())
	if err != nil {
		return "", err
	}
	defer res.Body.Close()
	var result struct {
		OpenID  string `json:"openid"`
		ErrCode int    `json:"errcode"`
	}
	if res.StatusCode != 200 || json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&result) != nil ||
		result.ErrCode != 0 || result.OpenID == "" {
		return "", errors.New("WeChat rejected mini-program login code")
	}
	return result.OpenID, nil
}

func createMiniOrder(event nuclio.Event, id identity, origin string) nuclio.Response {
	enabled, err := paymentChannelEnabled("jsapi")
	if err != nil {
		return response(503, map[string]any{"error": "commerce_unavailable"}, origin)
	}
	if !enabled {
		return response(503, map[string]any{"error": "mini_checkout_not_open"}, origin)
	}
	idem := strings.TrimSpace(event.GetHeaderString("Idempotency-Key"))
	if len(idem) < 8 || len(idem) > 128 {
		return response(400, map[string]any{"error": "invalid_idempotency_key"}, origin)
	}
	var input struct {
		SKU  string `json:"sku"`
		Code string `json:"code"`
	}
	if len(event.GetBody()) > 4096 || json.Unmarshal(event.GetBody(), &input) != nil ||
		input.SKU == "" || len(input.Code) < 4 || len(input.Code) > 2048 {
		return response(400, map[string]any{"error": "invalid_mini_order"}, origin)
	}
	cfg := wechatMiniConfig()
	if cfg.MchID == "" || cfg.PrivateKey == "" || cfg.AppID == "" {
		return response(503, map[string]any{"error": "wechat_mini_unavailable"}, origin)
	}
	openID, err := exchangeMiniCode(input.Code)
	if err != nil {
		return response(401, map[string]any{"error": "wechat_code_exchange_failed"}, origin)
	}
	out, err := rpc("order_start_jsapi", map[string]any{"p_subject": id.Subject, "p_sku": input.SKU,
		"p_idempotency_key": idem, "p_merchant_id": cfg.MchID}, false)
	if err != nil {
		return response(409, map[string]any{"error": "order_unavailable_or_conflict"}, origin)
	}
	if str(out["status"]) == "paid" {
		return response(200, out, origin)
	}
	if expires, err := time.Parse(time.RFC3339Nano, str(out["expires_at"])); err == nil && time.Now().After(expires) {
		return response(410, map[string]any{"error": "order_expired", "order_id": out["order_id"]}, origin)
	}
	prepayID := str(out["prepay_id"])
	if prepayID == "" {
		amount, ok := out["amount_minor"].(float64)
		expires, err := time.Parse(time.RFC3339Nano, str(out["expires_at"]))
		if !ok || amount <= 0 || amount > 2147483647 || err != nil || str(out["out_trade_no"]) == "" {
			return response(503, map[string]any{"error": "invalid_order", "order_id": out["order_id"]}, origin)
		}
		result, err := wechatpayx.CreateJSAPIOrder(client, cfg, wechatpayx.JSAPIOrderRequest{
			OutTradeNo: str(out["out_trade_no"]), Description: "RE8CH Credits", AmountFen: int(amount),
			OpenID: openID, Attach: str(out["order_id"]), ExpiresAt: expires,
		})
		if err != nil {
			return response(502, map[string]any{"error": "wechat_order_unknown", "order_id": out["order_id"]}, origin)
		}
		prepayID = result.PrepayID
		if _, err = rpc("attempt_bind_jsapi", map[string]any{"p_order_id": out["order_id"], "p_prepay_id": prepayID}, false); err != nil {
			return response(503, map[string]any{"error": "order_persist_failed", "order_id": out["order_id"]}, origin)
		}
	}
	params, err := wechatpayx.SignMiniPayment(cfg, prepayID)
	if err != nil {
		return response(503, map[string]any{"error": "payment_sign_failed", "order_id": out["order_id"]}, origin)
	}
	delete(out, "prepay_id")
	out["client_action"] = map[string]any{"params": params}
	return response(201, out, origin)
}
func createOrder(event nuclio.Event, id identity, origin string) nuclio.Response {
	enabled, err := paymentChannelEnabled("native")
	if err != nil {
		return response(503, map[string]any{"error": "commerce_unavailable"}, origin)
	}
	if !enabled {
		return response(503, map[string]any{"error": "checkout_not_open"}, origin)
	}
	idem := strings.TrimSpace(event.GetHeaderString("Idempotency-Key"))
	if len(idem) < 8 || len(idem) > 128 {
		return response(400, map[string]any{"error": "invalid_idempotency_key"}, origin)
	}
	var input struct {
		SKU string `json:"sku"`
	}
	if json.Unmarshal(event.GetBody(), &input) != nil || input.SKU == "" {
		return response(400, map[string]any{"error": "invalid_sku"}, origin)
	}
	cfg := wechatConfig()
	if cfg.MchID == "" || cfg.AppID == "" || cfg.PrivateKey == "" {
		return response(503, map[string]any{"error": "wechat_unavailable"}, origin)
	}
	out, err := rpc("order_start", map[string]any{"p_subject": id.Subject, "p_sku": input.SKU, "p_idempotency_key": idem, "p_merchant_id": cfg.MchID}, false)
	if err != nil {
		return response(409, map[string]any{"error": "order_unavailable_or_conflict"}, origin)
	}
	scene, err := rpc("order_checkout_scene", map[string]any{"p_order_id": out["order_id"]}, false)
	if err != nil || str(scene["scene"]) != "native" {
		return response(409, map[string]any{"error": "order_checkout_scene_conflict"}, origin)
	}
	if str(out["status"]) == "paid" {
		return response(200, out, origin)
	}
	if expires, err := time.Parse(time.RFC3339Nano, str(out["expires_at"])); err == nil && time.Now().After(expires) {
		return response(410, map[string]any{"error": "order_expired", "order_id": out["order_id"]}, origin)
	}
	if str(out["code_url"]) != "" {
		return response(200, out, origin)
	}
	amountValue, ok := out["amount_minor"].(float64)
	if !ok || amountValue <= 0 || amountValue > 2147483647 {
		return response(503, map[string]any{"error": "invalid_order_amount"}, origin)
	}
	amount := int(amountValue)
	tradeNo := str(out["out_trade_no"])
	expiresAt, err := time.Parse(time.RFC3339Nano, str(out["expires_at"]))
	if err != nil {
		return response(503, map[string]any{"error": "invalid_order_expiry"}, origin)
	}
	result, err := wechatpayx.CreateNativeOrder(client, cfg, wechatpayx.NativeOrderRequest{OutTradeNo: tradeNo, Description: "RE8CH Credits", AmountFen: amount, Attach: str(out["order_id"]), ExpiresAt: expiresAt})
	if err != nil {
		return response(502, map[string]any{"error": "wechat_order_unknown", "order_id": out["order_id"]}, origin)
	}
	_, err = rpc("attempt_bind", map[string]any{"p_order_id": out["order_id"], "p_code_url": result.CodeURL}, false)
	if err != nil {
		return response(503, map[string]any{"error": "order_persist_failed", "order_id": out["order_id"]}, origin)
	}
	out["code_url"] = result.CodeURL
	return response(201, out, origin)
}

func createServiceOrder(event nuclio.Event, id identity, origin string, mini bool) nuclio.Response {
	channel := "native"
	if mini {
		channel = "jsapi"
	}
	enabled, err := paymentChannelEnabled(channel)
	if err != nil {
		return response(503, map[string]any{"error": "commerce_unavailable"}, origin)
	}
	if !enabled {
		return response(503, map[string]any{"error": "checkout_not_open"}, origin)
	}
	idem := strings.TrimSpace(event.GetHeaderString("Idempotency-Key"))
	if len(idem) < 8 || len(idem) > 128 {
		return response(400, map[string]any{"error": "invalid_idempotency_key"}, origin)
	}
	var input struct {
		ServiceRef string `json:"service_ref"`
		Code       string `json:"code"`
	}
	if len(event.GetBody()) > 4096 || json.Unmarshal(event.GetBody(), &input) != nil || input.ServiceRef == "" ||
		(mini && (len(input.Code) < 4 || len(input.Code) > 2048)) {
		return response(400, map[string]any{"error": "invalid_service_order"}, origin)
	}
	tenant, err := activeTenant(event, id.Subject)
	if err != nil {
		return response(403, map[string]any{"error": "active_tenant_required"}, origin)
	}
	cfg := wechatConfig()
	if mini {
		cfg = wechatMiniConfig()
	}
	if cfg.MchID == "" || cfg.AppID == "" || cfg.PrivateKey == "" {
		return response(503, map[string]any{"error": "wechat_unavailable"}, origin)
	}
	rpcName := "service_order_start"
	if mini {
		rpcName = "service_order_start_jsapi"
	}
	out, err := rpc(rpcName, map[string]any{"p_subject": id.Subject, "p_consumer_tenant_ref": tenant,
		"p_service_ref": input.ServiceRef, "p_idempotency_key": idem, "p_merchant_id": cfg.MchID}, false)
	if err != nil {
		return response(409, map[string]any{"error": "service_unavailable_or_conflict"}, origin)
	}
	if str(out["status"]) == "paid" {
		return response(200, out, origin)
	}
	expires, err := time.Parse(time.RFC3339Nano, str(out["expires_at"]))
	amount, amountOK := out["amount_minor"].(float64)
	if err != nil || !amountOK || amount <= 0 || amount > 2147483647 || str(out["out_trade_no"]) == "" {
		return response(503, map[string]any{"error": "invalid_order", "order_id": out["order_id"]}, origin)
	}
	if time.Now().After(expires) {
		return response(410, map[string]any{"error": "order_expired", "order_id": out["order_id"]}, origin)
	}
	description := "AI inference service"
	if mini {
		openID, exchangeErr := exchangeMiniCode(input.Code)
		if exchangeErr != nil {
			return response(401, map[string]any{"error": "wechat_code_exchange_failed"}, origin)
		}
		prepayID := str(out["prepay_id"])
		if prepayID == "" {
			created, createErr := wechatpayx.CreateJSAPIOrder(client, cfg, wechatpayx.JSAPIOrderRequest{
				OutTradeNo: str(out["out_trade_no"]), Description: description, AmountFen: int(amount),
				OpenID: openID, Attach: str(out["order_id"]), ExpiresAt: expires,
			})
			if createErr != nil {
				return response(502, map[string]any{"error": "wechat_order_unknown", "order_id": out["order_id"]}, origin)
			}
			prepayID = created.PrepayID
			if _, err = rpc("attempt_bind_jsapi", map[string]any{"p_order_id": out["order_id"], "p_prepay_id": prepayID}, false); err != nil {
				return response(503, map[string]any{"error": "order_persist_failed", "order_id": out["order_id"]}, origin)
			}
		}
		params, signErr := wechatpayx.SignMiniPayment(cfg, prepayID)
		if signErr != nil {
			return response(503, map[string]any{"error": "payment_sign_failed", "order_id": out["order_id"]}, origin)
		}
		delete(out, "prepay_id")
		out["client_action"] = map[string]any{"params": params}
		return response(201, out, origin)
	}
	if str(out["code_url"]) != "" {
		return response(200, out, origin)
	}
	created, err := wechatpayx.CreateNativeOrder(client, cfg, wechatpayx.NativeOrderRequest{
		OutTradeNo: str(out["out_trade_no"]), Description: description, AmountFen: int(amount),
		Attach: str(out["order_id"]), ExpiresAt: expires,
	})
	if err != nil {
		return response(502, map[string]any{"error": "wechat_order_unknown", "order_id": out["order_id"]}, origin)
	}
	if _, err = rpc("attempt_bind", map[string]any{"p_order_id": out["order_id"], "p_code_url": created.CodeURL}, false); err != nil {
		return response(503, map[string]any{"error": "order_persist_failed", "order_id": out["order_id"]}, origin)
	}
	out["code_url"] = created.CodeURL
	return response(201, out, origin)
}

func webhook(event nuclio.Event) nuclio.Response {
	cfg := wechatConfig()
	raw := event.GetBody()
	headers := map[string]string{}
	for _, name := range []string{"Wechatpay-Timestamp", "Wechatpay-Nonce", "Wechatpay-Signature", "Wechatpay-Serial"} {
		headers[name] = event.GetHeaderString(name)
	}
	stamp, err := strconv.ParseInt(headers["Wechatpay-Timestamp"], 10, 64)
	if err != nil || time.Since(time.Unix(stamp, 0)) > 5*time.Minute || time.Until(time.Unix(stamp, 0)) > 5*time.Minute || headers["Wechatpay-Serial"] == "" || !wechatpayx.VerifyNotifySignature(cfg, headers, raw) {
		return response(401, map[string]any{"code": "FAIL", "message": "signature"}, "")
	}
	var body wechatpayx.NotifyBody
	if json.Unmarshal(raw, &body) != nil || body.ID == "" {
		return response(400, map[string]any{"code": "FAIL", "message": "body"}, "")
	}
	data, err := wechatpayx.DecryptResource(cfg, body.Resource)
	if err != nil {
		return response(500, map[string]any{"code": "FAIL", "message": "decrypt"}, "")
	}
	amount, _ := data["amount"].(map[string]any)
	total, _ := amount["total"].(float64)
	if str(data["mchid"]) != cfg.MchID || !configuredPayAppID(str(data["appid"])) || str(amount["currency"]) != "CNY" || total <= 0 || str(data["out_trade_no"]) == "" {
		return response(400, map[string]any{"code": "FAIL", "message": "mismatch"}, "")
	}
	if str(data["trade_state"]) == "SUCCESS" && (body.EventType != "TRANSACTION.SUCCESS" || str(data["transaction_id"]) == "") {
		return response(400, map[string]any{"code": "FAIL", "message": "state"}, "")
	}
	hash := sha256.Sum256(raw)
	_, err = rpc("wechat_apply", map[string]any{"p_event_id": body.ID, "p_event_type": body.EventType, "p_merchant_id": cfg.MchID, "p_out_trade_no": data["out_trade_no"], "p_transaction_id": data["transaction_id"], "p_trade_state": data["trade_state"], "p_amount_minor": int64(total), "p_currency": "CNY", "p_raw_sha256": hex.EncodeToString(hash[:])}, false)
	if err != nil {
		return response(500, map[string]any{"code": "FAIL", "message": "persist"}, "")
	}
	return response(200, map[string]any{"code": "SUCCESS", "message": "成功"}, "")
}

func reconcile(event nuclio.Event) nuclio.Response {
	secret := env("COMMERCE_RECONCILE_TOKEN", "")
	if secret == "" {
		return response(503, map[string]any{"error": "reconciliation_not_configured"}, "")
	}
	if subtle.ConstantTimeCompare([]byte(secret), []byte(event.GetHeaderString("X-Commerce-Reconcile-Token"))) != 1 {
		return response(401, map[string]any{"error": "unauthorized"}, "")
	}
	items, err := rpcArray("pending_reconciliation_claim", map[string]any{}, false)
	if err != nil {
		return response(503, map[string]any{"error": "commerce_unavailable"}, "")
	}
	cfg := wechatConfig()
	checked, settled, failed := 0, 0, 0
	for _, item := range items {
		order, _ := item.(map[string]any)
		tradeNo := str(order["out_trade_no"])
		if tradeNo == "" || str(order["merchant_id"]) != cfg.MchID {
			failed++
			continue
		}
		data, raw, err := wechatpayx.QueryNativeOrder(client, cfg, tradeNo)
		if err != nil {
			failed++
			continue
		}
		checked++
		state := str(data["trade_state"])
		if state != "SUCCESS" && state != "CLOSED" && state != "REVOKED" && state != "PAYERROR" && state != "NOTPAY" {
			continue
		}
		amount, _ := data["amount"].(map[string]any)
		total, _ := amount["total"].(float64)
		if str(data["mchid"]) != cfg.MchID || !configuredPayAppID(str(data["appid"])) || str(data["out_trade_no"]) != tradeNo || str(amount["currency"]) != "CNY" || total <= 0 || (state == "SUCCESS" && str(data["transaction_id"]) == "") {
			failed++
			continue
		}
		hash := sha256.Sum256(raw)
		eventID := "query:" + tradeNo + ":" + state + ":" + str(data["transaction_id"])
		_, err = rpc("wechat_apply", map[string]any{"p_event_id": eventID, "p_event_type": "QUERY." + state, "p_merchant_id": cfg.MchID, "p_out_trade_no": tradeNo, "p_transaction_id": data["transaction_id"], "p_trade_state": state, "p_amount_minor": int64(total), "p_currency": "CNY", "p_raw_sha256": hex.EncodeToString(hash[:])}, false)
		if err != nil {
			failed++
		} else {
			settled++
		}
	}
	return response(200, map[string]any{"checked": checked, "settled": settled, "failed": failed}, "")
}
