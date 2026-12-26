package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
	"re8ch/pkg/pgrstjwt"
)

var (
	creditsRWURL     = strings.TrimRight(env("CREDITS_POSTGREST_RW_BASE_URL", "https://db-rw.re8ch.com/identity/rest/v1"), "/")
	creditsROURL     = strings.TrimRight(env("CREDITS_POSTGREST_RO_BASE_URL", "https://db-ro.re8ch.com/identity/rest/v1"), "/")
	creditsJWTSecret = env("IDENTITY_PGRST_JWT_SECRET", "")
)

type creditsTopupInput struct {
	WalletID    string `json:"wallet_id"`
	AmountMinor int64  `json:"amount_minor"`
	Currency    string `json:"currency"`
	Connector   string `json:"connector"`
}
type creditsQuoteInput struct {
	WalletID   string `json:"wallet_id"`
	ServiceRef string `json:"service_ref"`
	Kind       string `json:"kind"`
	ScopeHash  string `json:"scope_hash"`
	Amount     int64  `json:"credits_amount"`
	ExpiresAt  string `json:"expires_at"`
	Reason     string `json:"adjustment_reason"`
}

func pricingAdmin(id identity) bool {
	for _, group := range id.Groups {
		if group == "re8ch:pricing-admins" {
			return true
		}
	}
	return false
}

func creditsUser(subject string) (string, error) {
	user := strings.TrimPrefix(subject, "re8ch:user:")
	if len(user) != 36 {
		return "", errors.New("invalid identity subject")
	}
	for i, c := range user {
		if i == 8 || i == 13 || i == 18 || i == 23 {
			if c != '-' {
				return "", errors.New("invalid identity subject")
			}
			continue
		}
		if !strings.ContainsRune("0123456789abcdefABCDEF", c) {
			return "", errors.New("invalid identity subject")
		}
	}
	return user, nil
}

func creditsRPC(base, role, actor, name string, payload map[string]any) (map[string]any, error) {
	claims := pgrstjwt.Claims{Role: role, Service: "credits", Issuer: "https://api.re8ch.com/payment", TTL: 2 * time.Minute}
	if role == "authenticated" {
		claims.ProductUserID = actor
	}
	if role == "credits_worker" && actor != "" {
		claims.Extra = map[string]any{"actor_id": actor}
	}
	token, err := pgrstjwt.Sign(creditsJWTSecret, claims)
	if err != nil {
		return nil, err
	}
	raw, _ := json.Marshal(payload)
	req, err := http.NewRequest("POST", base+"/rpc/"+name, bytes.NewReader(raw))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	res, err := httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(res.Body, 2<<20))
	if res.StatusCode < 200 || res.StatusCode >= 300 {
		return nil, fmt.Errorf("credits RPC %s status %d", name, res.StatusCode)
	}
	if len(bytes.TrimSpace(body)) == 0 || string(bytes.TrimSpace(body)) == "null" {
		return map[string]any{}, nil
	}
	var out map[string]any
	if err := json.Unmarshal(body, &out); err == nil {
		return out, nil
	}
	var scalar any
	if err := json.Unmarshal(body, &scalar); err != nil {
		return nil, err
	}
	return map[string]any{"result": scalar}, nil
}

func creditsRoute(event nuclio.Event, method, path, origin string) nuclio.Response {
	if billingCreditsEnabled() {
		return billingCreditsRoute(event, method, path, origin)
	}
	id, err := authenticate(event)
	if err != nil {
		return response(401, map[string]any{"error": "unauthorized"}, origin)
	}
	actor, err := creditsUser(id.Subject)
	if err != nil {
		return response(401, map[string]any{"error": "invalid_subject"}, origin)
	}
	parts := strings.Split(strings.Trim(path, "/"), "/")
	switch {
	case method == "POST" && path == "/v1/credits/wallets":
		var in struct {
			OwnerKind string `json:"owner_kind"`
			TenantRef string `json:"tenant_ref"`
		}
		if json.Unmarshal(event.GetBody(), &in) != nil {
			return response(400, map[string]any{"error": "invalid_wallet"}, origin)
		}
		out, err := creditsRPC(creditsRWURL, "authenticated", actor, "credits_wallet_ensure", map[string]any{
			"p_owner_kind": in.OwnerKind, "p_tenant_ref": in.TenantRef})
		if err != nil {
			return creditsError(origin, err)
		}
		return response(201, out, origin)
	case method == "GET" && path == "/v1/credits/wallets":
		out, err := creditsRPC(creditsROURL, "authenticated", actor, "credits_wallets", map[string]any{})
		if err != nil {
			return creditsError(origin, err)
		}
		return response(200, out, origin)
	case method == "GET" && len(parts) == 5 && parts[2] == "wallets" && parts[4] == "history":
		out, err := creditsRPC(creditsROURL, "authenticated", actor, "credits_history", map[string]any{"p_wallet": parts[3], "p_limit": 50})
		if err != nil {
			return creditsError(origin, err)
		}
		return response(200, out, origin)
	case method == "GET" && len(parts) == 4 && parts[2] == "rates":
		out, err := creditsRPC(creditsROURL, "authenticated", actor, "credits_rate", map[string]any{"p_currency": parts[3]})
		if err != nil {
			return creditsError(origin, err)
		}
		return response(200, out, origin)
	case method == "POST" && path == "/v1/credits/rates":
		if !pricingAdmin(id) {
			return response(403, map[string]any{"error": "pricing_admin_required"}, origin)
		}
		var in struct {
			Currency    string `json:"currency"`
			Numerator   int64  `json:"credits_numerator"`
			Denominator int64  `json:"minor_denominator"`
			SourceRef   string `json:"source_ref"`
			EffectiveAt string `json:"effective_at"`
		}
		if json.Unmarshal(event.GetBody(), &in) != nil {
			return response(400, map[string]any{"error": "invalid_rate"}, origin)
		}
		out, err := creditsRPC(creditsRWURL, "credits_pricing_admin", "", "credits_publish_rate", map[string]any{
			"p_currency": in.Currency, "p_numerator": in.Numerator, "p_denominator": in.Denominator,
			"p_source_ref": in.SourceRef, "p_effective_at": in.EffectiveAt})
		if err != nil {
			return creditsError(origin, err)
		}
		return response(201, out, origin)
	case method == "POST" && path == "/v1/credits/prices":
		if !pricingAdmin(id) {
			return response(403, map[string]any{"error": "pricing_admin_required"}, origin)
		}
		var in struct {
			ServiceRef  string `json:"service_ref"`
			Amount      int64  `json:"credits_amount"`
			SourceRef   string `json:"source_ref"`
			EffectiveAt string `json:"effective_at"`
		}
		if json.Unmarshal(event.GetBody(), &in) != nil {
			return response(400, map[string]any{"error": "invalid_price"}, origin)
		}
		out, err := creditsRPC(creditsRWURL, "credits_pricing_admin", "", "credits_publish_service_price", map[string]any{
			"p_service_ref": in.ServiceRef, "p_amount": in.Amount, "p_source_ref": in.SourceRef, "p_effective_at": in.EffectiveAt})
		if err != nil {
			return creditsError(origin, err)
		}
		return response(201, out, origin)
	case method == "POST" && path == "/v1/credits/topups":
		return creditsCreateTopup(event, id, actor, origin)
	case method == "POST" && path == "/v1/credits/quotes":
		var in creditsQuoteInput
		if json.Unmarshal(event.GetBody(), &in) != nil || in.WalletID == "" || in.ServiceRef == "" || in.ScopeHash == "" {
			return response(400, map[string]any{"error": "invalid_quote"}, origin)
		}
		role := "authenticated"
		if in.Kind == "custom" {
			role = "credits_worker"
			if !pricingAdmin(id) {
				return response(403, map[string]any{"error": "pricing_admin_required"}, origin)
			}
		}
		out, err := creditsRPC(creditsRWURL, role, actor, "credits_quote_create", map[string]any{
			"p_wallet": in.WalletID, "p_service": in.ServiceRef, "p_kind": in.Kind, "p_scope_hash": in.ScopeHash,
			"p_amount": in.Amount, "p_expires": in.ExpiresAt, "p_reason": in.Reason})
		if err != nil {
			return creditsError(origin, err)
		}
		return response(201, out, origin)
	case method == "POST" && len(parts) == 5 && parts[2] == "quotes" && parts[4] == "accept":
		out, err := creditsRPC(creditsRWURL, "authenticated", actor, "credits_quote_accept", map[string]any{"p_quote": parts[3]})
		if err != nil {
			return creditsError(origin, err)
		}
		return response(200, out, origin)
	default:
		return response(404, map[string]any{"error": "not_found"}, origin)
	}
}

func creditsError(origin string, err error) nuclio.Response {
	_ = err // Never reveal database errors or identifiers to the browser.
	return response(503, map[string]any{"error": "credits_unavailable"}, origin)
}

func creditsCreateTopup(event nuclio.Event, id identity, actor, origin string) nuclio.Response {
	idem := strings.TrimSpace(event.GetHeaderString("Idempotency-Key"))
	if len(idem) < 8 || len(idem) > 100 {
		return response(400, map[string]any{"error": "invalid_idempotency_key"}, origin)
	}
	var in creditsTopupInput
	if json.Unmarshal(event.GetBody(), &in) != nil || in.WalletID == "" || in.AmountMinor <= 0 {
		return response(400, map[string]any{"error": "invalid_topup"}, origin)
	}
	in.Currency = strings.ToUpper(in.Currency)
	if (in.Currency == "USD" && in.Connector != "stripe") ||
		(in.Currency == "CNY" && in.Connector != "wechatpay" && in.Connector != "alipay") {
		return response(400, map[string]any{"error": "unsupported_currency_connector"}, origin)
	}
	order, err := creditsRPC(creditsRWURL, "authenticated", actor, "credits_topup_prepare", map[string]any{
		"p_wallet": in.WalletID, "p_amount_minor": in.AmountMinor, "p_currency": in.Currency, "p_idempotency_key": idem})
	if err != nil {
		return creditsError(origin, err)
	}
	orderID := text(order["orderId"])
	if orderID == "" {
		return creditsError(origin, errors.New("empty order"))
	}
	paymentIdemHash := sha256.Sum256([]byte(actor + "|" + idem))
	paymentIdem := "credits:" + hex.EncodeToString(paymentIdemHash[:])
	reference := "credits:" + orderID
	created, err := rpc(rwURL, "payment_create", map[string]any{
		"p_tenant_id": tenantID, "p_payer_subject": id.Subject, "p_business_reference": reference,
		"p_amount_minor": in.AmountMinor, "p_currency": in.Currency, "p_idempotency_key": paymentIdem,
		"p_connector": in.Connector, "p_payment_scene": "credits_topup", "p_merchant_scope": merchantScope})
	if err != nil {
		return registryError(origin)
	}
	payment, attempt := object(created["payment"]), object(created["attempt"])
	paymentID := text(payment["id"])
	if _, err = creditsRPC(creditsRWURL, "credits_worker", "", "credits_topup_bind", map[string]any{"p_order": orderID, "p_payment": paymentID}); err != nil {
		return creditsError(origin, err)
	}
	action := object(attempt["client_action"])
	if text(attempt["orchestrator_id"]) == "" {
		hsInput := createInput{BusinessReference: reference, AmountMinor: in.AmountMinor, Currency: in.Currency, Connector: in.Connector, PaymentScene: "credits_topup"}
		hs, err := startHyperSwitch(paymentID, hsInput, id, tenantID, paymentIdem)
		if err != nil {
			return response(502, map[string]any{"error": "orchestrator_error", "orderId": orderID, "paymentId": paymentID}, origin)
		}
		action = object(hs["next_action"])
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
				return response(502, map[string]any{"error": "invalid_checkout_link", "orderId": orderID}, origin)
			}
			action = map[string]any{"checkout_url": checkoutURL}
		}
		raw, _ := json.Marshal(hs)
		bound, err := rpc(rwURL, "payment_bind_orchestrator", map[string]any{
			"p_payment_id": paymentID, "p_orchestrator_id": text(hs["payment_id"]), "p_status": normalize(text(hs["status"])),
			"p_client_action": action, "p_raw_hash_hex": shaHex(raw)})
		if err != nil {
			return registryError(origin)
		}
		payment, attempt = object(bound["payment"]), object(bound["attempt"])
	}
	return response(201, map[string]any{"order": order, "payment": publicPayment(payment, attempt), "client_action": action}, origin)
}

func init() {
	if os.Getenv("CREDITS_DISPATCH_ENABLED") != "true" || billingCreditsEnabled() {
		return
	}
	go func() {
		ticker := time.NewTicker(15 * time.Second)
		defer ticker.Stop()
		for {
			<-ticker.C
			_ = dispatchCreditEvent()
		}
	}()
}

func dispatchCreditEvent() error {
	item, err := rpc(rwURL, "credit_outbox_claim", map[string]any{})
	if err != nil || len(item) == 0 {
		return err
	}
	id := int64(number(item["id"]))
	eventID := text(item["eventId"])
	reference := text(item["businessReference"])
	if !strings.HasPrefix(reference, "credits:") || text(item["merchantScope"]) != merchantScope {
		return errors.New("invalid credit event")
	}
	orderID := strings.TrimPrefix(reference, "credits:")
	paymentID := text(item["paymentId"])
	var result map[string]any
	switch text(item["eventType"]) {
	case "payment.succeeded":
		actor, subjectErr := creditsUser(text(item["payerSubject"]))
		if subjectErr != nil {
			return subjectErr
		}
		result, err = creditsRPC(creditsRWURL, "credits_worker", "", "credits_topup_post", map[string]any{
			"p_order": orderID, "p_payment": paymentID, "p_payer": actor,
			"p_amount_minor": int64(number(item["amountMinor"])), "p_currency": text(item["currency"])})
	case "refund.succeeded":
		payload := object(item["payload"])
		result, err = creditsRPC(creditsRWURL, "credits_worker", "", "credits_topup_reverse", map[string]any{
			"p_order": orderID, "p_payment": paymentID, "p_ref": text(payload["refund_ref"]),
			"p_refund_minor": int64(number(payload["amount_minor"]))})
	default:
		return errors.New("unknown credit event")
	}
	_ = result
	if err != nil {
		return err
	}
	_, err = rpc(rwURL, "credit_outbox_ack", map[string]any{"p_id": id, "p_event_id": eventID})
	return err
}

func number(v any) float64 { value, _ := v.(float64); return value }
