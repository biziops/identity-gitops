package main

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
	"re8ch/pkg/funcmetrics"
	"re8ch/pkg/pgrstjwt"
)

var (
	authURL        = trim(env("RE8CH_AUTH_BASE_URL", "https://api.re8ch.com/auth"))
	rwURL          = trim(env("PAYMENT_POSTGREST_RW_BASE_URL", "https://db-rw.re8ch.com/payment"))
	roURL          = trim(env("PAYMENT_POSTGREST_RO_BASE_URL", "https://db-ro.re8ch.com/payment"))
	billingRWURL   = trim(env("BILLING_POSTGREST_RW_BASE_URL", "http://supabase-billing-rest.supabase-billing.svc.cluster.local:3000"))
	billingROURL   = trim(env("BILLING_POSTGREST_RO_BASE_URL", "http://supabase-billing-rest-ro.supabase-billing.svc.cluster.local:3000"))
	billingSecret  = env("BILLING_PGRST_JWT_SECRET", "")
	hsURL          = trim(env("HYPERSWITCH_BASE_URL", "http://hyperswitch-hyperswitch-server.payments.svc.cluster.local"))
	jwtSecret      = env("PGRST_JWT_SECRET", "")
	hsKey          = env("HYPERSWITCH_API_KEY", "")
	hsProfileID    = env("HYPERSWITCH_PROFILE_ID", "")
	webhookSecret  = env("HYPERSWITCH_WEBHOOK_SECRET", "")
	paypalURL      = trim(env("PAYPAL_BASE_URL", "https://api-m.sandbox.paypal.com"))
	paypalClientID = env("PAYPAL_CLIENT_ID", "")
	paypalSecret   = env("PAYPAL_CLIENT_SECRET", "")
	paypalWebhook  = env("PAYPAL_WEBHOOK_ID", "")
	tenantID       = env("PAYMENT_TENANT_ID", "re8ch")
	merchantScope  = env("HYPERSWITCH_MERCHANT_SCOPE", "re8ch")
	httpClient     = &http.Client{Timeout: 20 * time.Second}
)

type identity struct {
	Subject string   `json:"subject"`
	Issuer  string   `json:"issuer"`
	Groups  []string `json:"groups"`
}
type createInput struct {
	BusinessReference string `json:"business_reference"`
	AmountMinor       int64  `json:"amount_minor"`
	Currency          string `json:"currency"`
	Connector         string `json:"connector"`
	PaymentScene      string `json:"payment_scene"`
}

func Handler(_ *nuclio.Context, event nuclio.Event) (interface{}, error) {
	if result, ok := funcmetrics.MaybeMetrics("payment-registry-api", event); ok {
		return result, nil
	}
	return route(event), nil
}

func route(event nuclio.Event) nuclio.Response {
	method, path, origin := strings.ToUpper(event.GetMethod()), cleanPath(event.GetPath()), event.GetHeaderString("Origin")
	if method == "OPTIONS" {
		return response(204, map[string]any{}, origin)
	}
	if known, allowed, allow := paymentOpenAPIMethodAllowed(path, method); known && !allowed {
		result := response(405, map[string]any{"error": "method_not_allowed"}, origin)
		result.Headers["Allow"] = allow
		return result
	}
	if method == "GET" && path == "/v1/sandbox/topup-channels" {
		return sandboxTopupChannels(event, origin)
	}
	if path == "/v1/internal/bifurcate/occupancy-observations" {
		return nativeOccupancyObservation(event, method, origin)
	}
	if path == "/v1/internal/bifurcate/resource-observations" {
		return nativeResourceObservation(event, method, origin)
	}
	if strings.HasPrefix(path, "/v1/bifurcate/") || strings.HasPrefix(path, "/v1/credit-ledger/") {
		return nativeLedgerRoute(event, method, path, origin)
	}
	if method == "GET" && path == "/v1/openapi.yaml" {
		return paymentOpenAPIResponse(origin)
	}
	if method == "GET" && (path == "/" || path == "/healthz" || path == "/v1/healthz") {
		return response(200, map[string]any{"ok": true}, origin)
	}
	if method == "GET" && path == "/v1/readyz" {
		ready, err := billingReadRPC("billing_ready", map[string]any{})
		if err != nil || ready["ok"] != true {
			return response(503, map[string]any{"ok": false}, origin)
		}
		return response(200, map[string]any{"ok": true}, origin)
	}
	if method == "POST" && (path == "/v1/webhooks/software/stripe" || path == "/v1/webhooks/software/paypal" || path == "/v1/webhooks/software/usage/paypal" || path == "/v1/webhooks/software/usage/stripe") {
		return softwareWebhook(event, strings.TrimPrefix(path, "/v1/webhooks/software/"))
	}
	if method == "POST" && path == "/v1/webhooks/wechat" {
		return nativeWechatWebhook(event)
	}
	if method == "POST" && path == "/v1/webhooks/hyperswitch" {
		return webhook(event)
	}
	if method == "POST" && path == "/v1/webhooks/paypal" {
		return paypalWebhookHandler(event)
	}
	if method == "POST" && path == "/v1/webhooks/stripe" {
		// Provider endpoints are published before their dashboard destinations so
		// neither provider ever targets a 404 route during cutover. They remain
		// fail-closed until the provider-specific verifier is configured.
		return response(503, map[string]any{"error": "provider_webhook_not_configured"}, "")
	}
	if method == "POST" && strings.HasPrefix(path, "/v1/internal/credits/") {
		return billingInternalRoute(event, path, origin)
	}
	if method == "POST" && (path == "/v1/auth/wechat/code" || path == "/v1/auth/alipay/code") {
		return nativeAuth(event, path, origin)
	}
	if strings.HasPrefix(path, "/v1/credits/") || path == "/v1/credits" {
		return creditsRoute(event, method, path, origin)
	}
	id, err := authenticate(event)
	if err != nil {
		return response(401, map[string]any{"error": "unauthorized"}, origin)
	}
	if method == "POST" && path == "/v1/software-access/provider" {
		return providerAccess(event, id, origin)
	}
	if method == "GET" && path == "/v1/me/payments" {
		return listMyPayments(event, id)
	}
	if method == "GET" && path == "/v1/paypal/config" {
		if paypalClientID == "" {
			return response(503, map[string]any{"error": "paypal_not_configured"}, origin)
		}
		return response(200, map[string]any{"client_id": paypalClientID, "currency": "USD", "intent": "capture"}, origin)
	}
	selectedTenant, err := authorizedTenant(event.GetHeaderString("X-RE8CH-Tenant"), id)
	if err != nil {
		return response(403, map[string]any{"error": "tenant_access_denied"}, origin)
	}
	switch {
	case method == "GET" && path == "/v1/software-access":
		return readSoftwareAccess(event, id, selectedTenant, origin)
	case method == "POST" && path == "/v1/software-usage-checkouts":
		return usageCheckout(event, id, selectedTenant, origin)
	case method == "POST" && path == "/v1/software-checkouts":
		return contractCheckout(event, id, selectedTenant, origin)
	case method == "POST" && path == "/v1/sandbox/software-checkouts":
		return softwareSandboxRoute(event, selectedTenant, id.Subject, origin)
	case method == "POST" && path == "/v1/payments":
		return response(410, map[string]any{"error": "cash_exchange_requires_funds_pool"}, origin)
	case method == "GET" && path == "/v1/payments":
		return listPayments(event, id, selectedTenant)
	case method == "GET" && strings.HasPrefix(path, "/v1/payments/"):
		return getPayment(event, id, selectedTenant, strings.TrimPrefix(path, "/v1/payments/"))
	default:
		return response(404, map[string]any{"error": "not_found"}, origin)
	}
}

// Registry advertises a checkout only. Commerce rechecks the active tenant
// and wallet binding before creating any test order.
func sandboxTopupChannels(event nuclio.Event, origin string) nuclio.Response {
	if os.Getenv("PAYMENT_NILE_SANDBOX") != "true" {
		return response(404, map[string]string{"error": "channel_disabled"}, origin)
	}
	bearer := event.GetHeaderString("Authorization")
	if !strings.HasPrefix(bearer, "Bearer ") {
		return response(401, map[string]string{"error": "bearer_required"}, origin)
	}
	id, err := authenticateHeaders(bearer, "")
	if err != nil {
		return response(401, map[string]string{"error": "unauthorized"}, origin)
	}
	tenant, err := authorizedTenant(event.GetHeaderString("X-RE8CH-Tenant"), id)
	if err != nil || tenant == "" || tenant == "admin" || tenant != os.Getenv("PAYMENT_NILE_TENANT") ||
		id.Subject != "re8ch:user:"+os.Getenv("PAYMENT_NILE_PAYER_UUID") {
		return response(403, map[string]string{"error": "channel_denied"}, origin)
	}
	return response(200, map[string]any{"items": []map[string]any{{
		"channel":   "usdt_tron_nile",
		"sandbox":   true,
		"discovery": "https://api.re8ch.com/commerce/v1/crypto/channels",
		"checkout":  "https://api.re8ch.com/commerce/v1/crypto/checkout",
	}}}, origin)
}

func listMyPayments(event nuclio.Event, id identity) nuclio.Response {
	origin := event.GetHeaderString("Origin")
	rawURL := event.GetURL()
	if rawURL == "" {
		rawURL = event.GetPath()
	}
	u, err := url.Parse(rawURL)
	if err != nil {
		return response(400, map[string]any{"error": "invalid_cursor"}, origin)
	}
	before, beforeID := u.Query().Get("before"), u.Query().Get("before_id")
	if (before == "") != (beforeID == "") {
		return response(400, map[string]any{"error": "invalid_cursor"}, origin)
	}
	if before != "" {
		if _, err := time.Parse(time.RFC3339Nano, before); err != nil {
			return response(400, map[string]any{"error": "invalid_cursor"}, origin)
		}
		if _, err := creditsUser("re8ch:user:" + beforeID); err != nil {
			return response(400, map[string]any{"error": "invalid_cursor"}, origin)
		}
	}
	out, err := rpc(roURL, "payment_list_mine", map[string]any{
		"p_payer_subject": id.Subject, "p_before_created": nilIfEmpty(before),
		"p_before_id": nilIfEmpty(beforeID), "p_limit": 51})
	if err != nil {
		return registryError(origin)
	}
	items, _ := out["items"].([]any)
	if items == nil {
		items = []any{}
	}
	hasMore := len(items) > 50
	if hasMore {
		items = items[:50]
	}
	return response(200, map[string]any{"items": items, "hasMore": hasMore}, origin)
}

func nilIfEmpty(value string) any {
	if value == "" {
		return nil
	}
	return value
}

func nativeAuth(event nuclio.Event, path, origin string) nuclio.Response {
	provider := strings.Split(path, "/")[3]
	req, _ := http.NewRequest("POST", authURL+"/native/"+provider, bytes.NewReader(event.GetBody()))
	req.Header.Set("Content-Type", "application/json")
	res, err := httpClient.Do(req)
	if err != nil {
		return response(503, map[string]any{"error": "identity_unavailable"}, origin)
	}
	defer res.Body.Close()
	raw, _ := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	var body any
	if json.Unmarshal(raw, &body) != nil {
		body = map[string]any{"error": "identity_invalid_response"}
	}
	return response(res.StatusCode, body, origin)
}

func authenticate(event nuclio.Event) (identity, error) {
	return authenticateHeaders(event.GetHeaderString("Authorization"), event.GetHeaderString("Cookie"))
}

func authenticateHeaders(bearer, cookie string) (identity, error) {
	endpoint := "/me"
	if strings.HasPrefix(bearer, "Bearer ") {
		endpoint = "/v2/me"
	}
	req, _ := http.NewRequest("GET", authURL+endpoint, nil)
	if bearer != "" {
		req.Header.Set("Authorization", bearer)
	}
	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}
	res, err := httpClient.Do(req)
	if err != nil {
		return identity{}, err
	}
	defer res.Body.Close()
	var wrapper struct {
		Identity *struct {
			Subject       string   `json:"subject"`
			Issuer        string   `json:"issuer"`
			Groups        []string `json:"groups"`
			Organizations []struct {
				TenantRef string `json:"tenantRef"`
				Role      string `json:"role"`
			} `json:"organizations"`
		} `json:"identity"`
	}
	if res.StatusCode != 200 || json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&wrapper) != nil || wrapper.Identity == nil || wrapper.Identity.Subject == "" {
		return identity{}, errors.New("sign in required")
	}
	id := identity{Subject: wrapper.Identity.Subject, Issuer: wrapper.Identity.Issuer, Groups: wrapper.Identity.Groups}
	if endpoint == "/v2/me" {
		if _, err := creditsUser(id.Subject); err != nil {
			return identity{}, errors.New("invalid GoTrue subject")
		}
		id.Subject = "re8ch:user:" + id.Subject
		for _, org := range wrapper.Identity.Organizations {
			if org.TenantRef != "" && org.Role != "" && !strings.Contains(org.TenantRef, ":") && !strings.Contains(org.Role, ":") {
				id.Groups = append(id.Groups, "tenant:"+org.TenantRef+":"+org.Role)
			}
		}
	}
	return id, nil
}

func authorizedTenant(requested string, id identity) (string, error) {
	requested = strings.TrimSpace(requested)
	allowed := map[string]bool{}
	for _, group := range id.Groups {
		parts := strings.Split(group, ":")
		if len(parts) == 3 && parts[0] == "tenant" && parts[1] != "" {
			allowed[parts[1]] = true
		}
	}
	if requested != "" {
		if allowed[requested] {
			return requested, nil
		}
		return "", errors.New("tenant access denied")
	}
	if len(allowed) == 1 {
		for value := range allowed {
			return value, nil
		}
	}
	return "", errors.New("tenant selection required")
}

func createPayment(event nuclio.Event, id identity, selectedTenant string) nuclio.Response {
	origin, idem := event.GetHeaderString("Origin"), strings.TrimSpace(event.GetHeaderString("Idempotency-Key"))
	if idem == "" {
		return response(400, map[string]any{"error": "missing_idempotency_key"}, origin)
	}
	var in createInput
	if json.Unmarshal(event.GetBody(), &in) != nil || in.AmountMinor <= 0 || strings.TrimSpace(in.BusinessReference) == "" {
		return response(400, map[string]any{"error": "invalid_payment"}, origin)
	}
	if strings.HasPrefix(strings.ToLower(in.BusinessReference), "credits:") {
		return response(400, map[string]any{"error": "reserved_business_reference"}, origin)
	}
	if in.Currency == "" {
		in.Currency = "CNY"
	}
	if in.Connector != "wechatpay" && in.Connector != "alipay" && in.Connector != "stripe" && in.Connector != "paypal" {
		return response(400, map[string]any{"error": "unsupported_connector"}, origin)
	}
	if in.PaymentScene == "software_service_fee" && (in.Connector == "paypal" || in.Connector == "stripe") {
		if !approvedServiceFee(in.AmountMinor, in.Currency) {
			return response(400, map[string]any{"error": "unsupported_service_fee_tier"}, origin)
		}
	}
	if in.Connector == "paypal" {
		if in.PaymentScene != "software_service_fee" {
			return response(400, map[string]any{"error": "unsupported_payment_scene"}, origin)
		}
	}
	created, err := rpc(rwURL, "payment_create", map[string]any{"p_tenant_id": selectedTenant, "p_payer_subject": id.Subject, "p_business_reference": in.BusinessReference, "p_amount_minor": in.AmountMinor, "p_currency": strings.ToUpper(in.Currency), "p_idempotency_key": idem, "p_connector": in.Connector, "p_payment_scene": in.PaymentScene, "p_merchant_scope": merchantScope})
	if err != nil {
		return registryError(origin)
	}
	payment, attempt := object(created["payment"]), object(created["attempt"])
	paymentID := text(payment["id"])
	if text(attempt["orchestrator_id"]) != "" {
		out := publicPayment(payment, attempt)
		if action := object(attempt["client_action"]); len(action) != 0 {
			out["client_action"] = action
		}
		return response(200, out, origin)
	}
	if in.Connector == "paypal" {
		order, err := startPayPalOrder(paymentID, in, id, selectedTenant, idem)
		if err != nil {
			return response(502, map[string]any{"error": "provider_error", "id": paymentID, "status": "processing"}, origin)
		}
		checkoutURL := paypalApprovalURL(order)
		if !validPayPalApprovalURL(checkoutURL) {
			return response(502, map[string]any{"error": "invalid_checkout_link", "id": paymentID, "status": "processing"}, origin)
		}
		raw, _ := json.Marshal(order)
		bound, err := rpc(rwURL, "payment_bind_provider", map[string]any{
			"p_payment_id": paymentID, "p_provider": "paypal", "p_provider_id": text(order["id"]),
			"p_status": "requires_action", "p_client_action": map[string]any{"checkout_url": checkoutURL}, "p_raw_hash_hex": shaHex(raw),
		})
		if err != nil {
			return registryError(origin)
		}
		out := publicPayment(object(bound["payment"]), object(bound["attempt"]))
		out["client_action"] = map[string]any{"checkout_url": checkoutURL, "order_id": text(order["id"])}
		return response(201, out, origin)
	}
	hs, err := startHyperSwitch(paymentID, in, id, selectedTenant, idem)
	if err != nil {
		return response(502, map[string]any{"error": "orchestrator_error", "id": paymentID, "status": "processing"}, origin)
	}
	action := object(hs["next_action"])
	if len(action) == 0 {
		action = object(hs["client_action"])
	}
	if in.Connector == "stripe" {
		link := object(hs["payment_link"])
		checkoutURL := text(link["secure_link"])
		if checkoutURL == "" {
			checkoutURL = text(link["link"])
		}
		if !validCheckoutURL(checkoutURL) {
			return response(502, map[string]any{"error": "invalid_checkout_link", "id": paymentID, "status": "processing"}, origin)
		}
		action = map[string]any{"checkout_url": checkoutURL}
	}
	raw, _ := json.Marshal(hs)
	bound, err := rpc(rwURL, "payment_bind_orchestrator", map[string]any{"p_payment_id": paymentID, "p_orchestrator_id": text(hs["payment_id"]), "p_status": normalize(text(hs["status"])), "p_client_action": action, "p_raw_hash_hex": shaHex(raw)})
	if err != nil {
		return registryError(origin)
	}
	out := publicPayment(object(bound["payment"]), object(bound["attempt"]))
	out["client_action"] = action
	return response(201, out, origin)
}

func approvedServiceFee(amountMinor int64, currency string) bool {
	if strings.ToUpper(strings.TrimSpace(currency)) != "USD" {
		return false
	}
	for _, approved := range [...]int64{2500, 5000, 10000, 25500} {
		if amountMinor == approved {
			return true
		}
	}
	return false
}

func startHyperSwitch(paymentID string, in createInput, id identity, selectedTenant, idem string) (map[string]any, error) {
	if hsKey == "" {
		return nil, errors.New("HyperSwitch is not configured")
	}
	if in.Connector == "stripe" && hsProfileID == "" {
		return nil, errors.New("HyperSwitch Stripe profile is not configured")
	}
	body := hyperSwitchPaymentRequest(paymentID, in, id, selectedTenant)
	raw, _ := json.Marshal(body)
	req, _ := http.NewRequest("POST", hsURL+"/payments", bytes.NewReader(raw))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("api-key", hsKey)
	req.Header.Set("Idempotency-Key", idem)
	res, err := httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	responseRaw, _ := io.ReadAll(io.LimitReader(res.Body, 2<<20))
	if res.StatusCode < 200 || res.StatusCode >= 300 {
		return nil, fmt.Errorf("HyperSwitch status %d", res.StatusCode)
	}
	var out map[string]any
	if json.Unmarshal(responseRaw, &out) != nil {
		return nil, errors.New("invalid HyperSwitch response")
	}
	return out, nil
}

func hyperSwitchPaymentRequest(paymentID string, in createInput, id identity, selectedTenant string) map[string]any {
	body := map[string]any{"payment_id": paymentID, "amount": in.AmountMinor, "currency": strings.ToUpper(in.Currency), "description": "RE8CH " + in.BusinessReference, "metadata": map[string]any{"re8ch_payment_id": paymentID, "business_reference": in.BusinessReference, "tenant_id": selectedTenant, "payer_subject": id.Subject}, "routing": map[string]any{"type": "single", "data": in.Connector}}
	if in.Connector == "stripe" {
		body["profile_id"] = hsProfileID
		body["confirm"] = false
		body["payment_link"] = true
		body["return_url"] = "https://auth.re8ch.com/#billing"
		body["allowed_payment_method_types"] = []string{"credit", "debit"}
	} else {
		body["confirm"] = true
		body["payment_method"] = "wallet"
		methodType := in.Connector
		switch in.Connector {
		case "wechatpay":
			methodType = "we_chat_pay"
		case "alipay":
			methodType = "ali_pay"
		}
		body["payment_method_type"] = methodType
	}
	return body
}

func validCheckoutURL(raw string) bool {
	u, err := url.Parse(raw)
	return err == nil && u.Scheme == "https" && u.Host == "pay-api.service.re8ch.com" && u.User == nil && u.Fragment == ""
}

func listPayments(event nuclio.Event, id identity, selectedTenant string) nuclio.Response {
	origin := event.GetHeaderString("Origin")
	out, err := rpc(roURL, "payment_list", map[string]any{"p_tenant_id": selectedTenant, "p_payer_subject": id.Subject, "p_limit": 50})
	if err != nil {
		return registryError(origin)
	}
	items, _ := out["result"].([]any)
	if items == nil {
		for _, value := range out {
			if array, ok := value.([]any); ok {
				items = array
				break
			}
		}
	}
	if items == nil {
		items = []any{}
	}
	return response(200, map[string]any{"items": items}, origin)
}

func getPayment(event nuclio.Event, id identity, selectedTenant, paymentID string) nuclio.Response {
	origin := event.GetHeaderString("Origin")
	out, err := rpc(roURL, "payment_get", map[string]any{"p_payment_id": paymentID, "p_tenant_id": selectedTenant, "p_payer_subject": id.Subject})
	if err != nil {
		return registryError(origin)
	}
	if len(out) == 0 {
		return response(404, map[string]any{"error": "not_found"}, origin)
	}
	return response(200, out, origin)
}

func webhook(event nuclio.Event) nuclio.Response {
	if webhookSecret == "" {
		return response(503, map[string]any{"error": "webhook_not_configured"}, "")
	}
	raw := event.GetBody()
	if !validHMAC(raw, event.GetHeaderString("x-webhook-signature-512"), webhookSecret) {
		return response(401, map[string]any{"error": "invalid_signature"}, "")
	}
	var envelope map[string]any
	if json.Unmarshal(raw, &envelope) != nil {
		return response(400, map[string]any{"error": "invalid_json"}, "")
	}
	eventType, payment, status := parseHyperSwitchWebhook(envelope)
	if eventType == "" || len(payment) == 0 {
		return response(400, map[string]any{"error": "invalid_webhook_content"}, "")
	}
	if strings.HasPrefix(eventType, "refund") {
		if (eventType == "refund_succeeded" || eventType == "refund.succeeded") && status != "succeeded" {
			return response(400, map[string]any{"error": "inconsistent_webhook_status"}, "")
		}
		if status != "succeeded" {
			return response(200, map[string]any{"received": true}, "")
		}
		refundRef := text(payment["refund_id"])
		if refundRef == "" {
			refundRef = text(payment["id"])
		}
		if refundRef == "" {
			refundRef = text(envelope["event_id"])
		}
		_, err := rpc(rwURL, "refund_apply_webhook", map[string]any{
			"p_orchestrator_id": text(payment["payment_id"]), "p_refund_ref": refundRef,
			"p_source_event_id": text(envelope["event_id"]), "p_amount_minor": payment["amount"],
			"p_currency": text(payment["currency"]), "p_status": status,
			"p_raw_hash_hex": shaHex(raw), "p_signature_verified": true,
		})
		if err != nil {
			return registryError("")
		}
		return response(200, map[string]any{"received": true}, "")
	}
	if status == "succeeded" && eventType != "payment_succeeded" && eventType != "payment.succeeded" && eventType != "payment_captured" {
		return response(400, map[string]any{"error": "inconsistent_webhook_status"}, "")
	}
	_, err := rpc(rwURL, "payment_apply_webhook", map[string]any{"p_orchestrator_id": text(payment["payment_id"]), "p_source_event_id": text(envelope["event_id"]), "p_status": status, "p_event_type": eventType, "p_occurred_at": text(payment["updated"]), "p_normalized_payload": map[string]any{"payment_id": payment["payment_id"], "status": status, "event_type": eventType, "amount": payment["amount"], "currency": payment["currency"]}, "p_raw_hash_hex": shaHex(raw), "p_signature_verified": true})
	if err != nil {
		return registryError("")
	}
	return response(200, map[string]any{"received": true}, "")
}

func parseHyperSwitchWebhook(envelope map[string]any) (string, map[string]any, string) {
	eventType := strings.ToLower(text(envelope["event_type"]))
	if eventType == "" {
		eventType = strings.ToLower(text(envelope["type"]))
	}
	content := object(envelope["content"])
	if len(content) == 0 {
		content = object(envelope["data"])
	}
	item := object(content["object"])
	if len(item) == 0 {
		item = content
	}
	status := normalize(text(item["status"]))
	if text(item["status"]) == "" {
		if strings.HasSuffix(eventType, "succeeded") || eventType == "payment_captured" {
			status = "succeeded"
		}
	}
	return eventType, item, status
}

func rpc(base, name string, payload map[string]any) (map[string]any, error) {
	return rpcWithRole(base, jwtSecret, "payment_pgrst", "payment", name, payload)
}

func billingReadRPC(name string, payload map[string]any) (map[string]any, error) {
	return rpcWithRole(billingROURL, billingSecret, "payment_app_ro", "", name, payload)
}

func billingWriteRPC(name string, payload map[string]any) (map[string]any, error) {
	return rpcWithRole(billingRWURL, billingSecret, "payment_app_rw", "", name, payload)
}

func rpcWithRole(base, secret, role, audience, name string, payload map[string]any) (map[string]any, error) {
	token, err := pgrstjwt.Sign(secret, pgrstjwt.Claims{Role: role, Service: "payment", Issuer: "https://api.re8ch.com/payment", Audience: audience, TenantID: tenantID, TTL: 2 * time.Minute})
	if err != nil {
		return nil, err
	}
	raw, _ := json.Marshal(payload)
	var body []byte
	var status int
	for attempt := 0; attempt < 3; attempt++ {
		req, _ := http.NewRequest("POST", base+"/rpc/"+name, bytes.NewReader(raw))
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Accept-Profile", "payment_api")
		req.Header.Set("Content-Profile", "payment_api")
		res, requestErr := httpClient.Do(req)
		if requestErr != nil {
			return nil, requestErr
		}
		status = res.StatusCode
		body, _ = io.ReadAll(io.LimitReader(res.Body, 2<<20))
		_ = res.Body.Close()
		if status >= 200 && status < 300 {
			break
		}
		if !bytes.Contains(body, []byte(`"code":"40001"`)) || attempt == 2 {
			return nil, rpcStatusError{name: name, status: status}
		}
		time.Sleep(time.Duration(attempt+1) * 20 * time.Millisecond)
	}
	if status < 200 || status >= 300 {
		return nil, rpcStatusError{name: name, status: status}
	}
	var out map[string]any
	if json.Unmarshal(body, &out) == nil {
		return out, nil
	}
	var array []map[string]any
	if json.Unmarshal(body, &array) == nil && len(array) > 0 {
		return array[0], nil
	}
	return nil, errors.New("invalid database response")
}

type rpcStatusError struct {
	name   string
	status int
}

func (e rpcStatusError) Error() string {
	return fmt.Sprintf("database RPC %s status %d", e.name, e.status)
}

func response(status int, body any, origin string) nuclio.Response {
	raw, _ := json.Marshal(body)
	// Header names below are public protocol literals.
	headers := map[string]interface{}{"Cache-Control": "no-store", "Access-Control-Allow-Methods": "GET,POST,PATCH,OPTIONS", "Access-Control-Allow-Headers": "Authorization,Content-Type,Idempotency-Key,X-RE8CH-Tenant", "Vary": "Origin"} // gitleaks:allow -- public HTTP header names
	if origin != "" {
		headers["Access-Control-Allow-Origin"] = origin
	}
	return nuclio.Response{StatusCode: status, ContentType: "application/json; charset=utf-8", Headers: headers, Body: raw}
}
func registryError(origin string) nuclio.Response {
	return response(500, map[string]any{"error": "payment_registry_error"}, origin)
}
func cleanPath(path string) string {
	path = strings.Split(path, "?")[0]
	if i := strings.Index(path, "/payment/"); i >= 0 {
		path = path[i+len("/payment"):]
	}
	return "/" + strings.TrimLeft(path, "/")
}
func env(key, fallback string) string {
	if value := strings.TrimSpace(os.Getenv(key)); value != "" {
		return value
	}
	return fallback
}
func trim(value string) string { return strings.TrimRight(value, "/") }
func object(value any) map[string]any {
	if result, ok := value.(map[string]any); ok {
		return result
	}
	return map[string]any{}
}
func text(value any) string { result, _ := value.(string); return result }
func normalize(value string) string {
	switch strings.ToLower(value) {
	case "succeeded", "charged", "captured":
		return "succeeded"
	case "failed", "failure":
		return "failed"
	case "cancelled", "canceled":
		return "cancelled"
	case "requires_payment_method", "requires_customer_action", "requires_action":
		return "requires_action"
	default:
		return "processing"
	}
}
func shaHex(body []byte) string { sum := sha256.Sum256(body); return hex.EncodeToString(sum[:]) }
func validHMAC(body []byte, provided, secret string) bool {
	mac := hmac.New(sha512.New, []byte(secret))
	_, _ = mac.Write(body)
	want := mac.Sum(nil)
	provided = strings.TrimSpace(provided)
	if got, err := hex.DecodeString(provided); err == nil && hmac.Equal(got, want) {
		return true
	}
	if got, err := base64.StdEncoding.DecodeString(provided); err == nil && hmac.Equal(got, want) {
		return true
	}
	return false
}
func publicPayment(payment, attempt map[string]any) map[string]any {
	return map[string]any{"id": payment["id"], "business_reference": payment["business_reference"], "amount_minor": payment["amount_minor"], "currency": payment["currency"], "status": payment["status"], "created_at": payment["created_at"], "attempt": map[string]any{"connector": attempt["connector"], "payment_scene": attempt["payment_scene"], "status": attempt["status"]}}
}
