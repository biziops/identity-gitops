package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"strconv"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

type billingUsageEventInput struct {
	EventID        string `json:"event_id"`
	ServiceRef     string `json:"service_ref"`
	WalletID       string `json:"wallet_id"`
	MeterCode      string `json:"meter_code"`
	Quantity       string `json:"quantity"`
	PeriodStart    string `json:"period_start"`
	PeriodEnd      string `json:"period_end"`
	EvidenceSHA256 string `json:"evidence_sha256"`
	SourceKind     string `json:"source_kind"`
}

type bifurcateUsageEnvelope struct {
	Event      map[string]any `json:"event"`
	ServiceRef string         `json:"service_ref"`
	MeterCode  string         `json:"meter_code"`
}

func normalizeBifurcateUsage(raw []byte) (billingUsageEventInput, error) {
	var envelope bifurcateUsageEnvelope
	if json.Unmarshal(raw, &envelope) != nil || len(envelope.Event) == 0 {
		var direct billingUsageEventInput
		if json.Unmarshal(raw, &direct) != nil {
			return direct, errors.New("invalid usage payload")
		}
		return direct, nil
	}
	tenantRef := strings.TrimSpace(text(envelope.Event["tenantRef"]))
	quantity, ok := envelope.Event["quantity"].(float64)
	if tenantRef == "" || !ok || quantity <= 0 {
		return billingUsageEventInput{}, errors.New("invalid Bifurcate usage event")
	}
	wallet, err := billingWriteRPC("billing_wallet_ensure", map[string]any{
		"p_owner_kind": "organization", "p_owner_ref": tenantRef,
	})
	if err != nil || text(wallet["id"]) == "" {
		return billingUsageEventInput{}, errors.New("billing wallet resolution failed")
	}
	evidence, _ := json.Marshal(envelope.Event)
	digest := sha256.Sum256(evidence)
	return billingUsageEventInput{
		EventID: text(envelope.Event["eventId"]), ServiceRef: envelope.ServiceRef,
		WalletID: text(wallet["id"]), MeterCode: envelope.MeterCode,
		Quantity:    strconv.FormatFloat(quantity, 'g', -1, 64),
		PeriodStart: text(envelope.Event["periodStart"]), PeriodEnd: text(envelope.Event["periodEnd"]),
		EvidenceSHA256: hex.EncodeToString(digest[:]), SourceKind: "platform_gateway",
	}, nil
}

func billingInternalRoute(event nuclio.Event, path, origin string) nuclio.Response {
	provided := strings.TrimSpace(strings.TrimPrefix(event.GetHeaderString("Authorization"), "Bearer "))
	if !billingUsageAuthorized(provided) {
		return response(401, map[string]any{"error": "unauthorized"}, origin)
	}
	switch path {
	case "/v1/internal/credits/usage-events":
		in, normalizeErr := normalizeBifurcateUsage(event.GetBody())
		if normalizeErr != nil {
			return response(400, map[string]any{"error": "invalid_usage_event"}, origin)
		}
		quantity, quantityErr := strconv.ParseFloat(in.Quantity, 64)
		_, startErr := time.Parse(time.RFC3339, in.PeriodStart)
		_, endErr := time.Parse(time.RFC3339, in.PeriodEnd)
		if in.EventID == "" || in.ServiceRef == "" || in.WalletID == "" || in.MeterCode == "" ||
			quantityErr != nil || quantity <= 0 || startErr != nil || endErr != nil ||
			len(in.EvidenceSHA256) != 64 ||
			(in.SourceKind != "platform_gateway" && in.SourceKind != "signed_provider") {
			return response(400, map[string]any{"error": "invalid_usage_event"}, origin)
		}
		out, err := billingWriteRPC("billing_usage_record", map[string]any{
			"p_event_id": in.EventID, "p_service_ref": in.ServiceRef, "p_account": in.WalletID,
			"p_meter_code": in.MeterCode, "p_quantity": in.Quantity,
			"p_period_start": in.PeriodStart, "p_period_end": in.PeriodEnd,
			"p_evidence_sha256": strings.ToLower(in.EvidenceSHA256), "p_source_kind": in.SourceKind})
		if err != nil {
			return registryError(origin)
		}
		return response(202, out, origin)
	case "/v1/internal/credits/usage-settle":
		var in struct {
			Before string `json:"before"`
			Limit  int    `json:"limit"`
		}
		if len(event.GetBody()) > 0 && json.Unmarshal(event.GetBody(), &in) != nil {
			return response(400, map[string]any{"error": "invalid_settlement_window"}, origin)
		}
		if in.Before == "" {
			in.Before = time.Now().UTC().Truncate(time.Hour).Format(time.RFC3339)
		}
		if _, err := time.Parse(time.RFC3339, in.Before); err != nil || in.Limit < 0 || in.Limit > 2000 {
			return response(400, map[string]any{"error": "invalid_settlement_window"}, origin)
		}
		if in.Limit == 0 {
			in.Limit = 500
		}
		out, err := billingWriteRPC("billing_usage_settle_hour", map[string]any{
			"p_before": in.Before, "p_limit": in.Limit})
		if err != nil {
			return registryError(origin)
		}
		return response(200, out, origin)
	default:
		parts := strings.Split(strings.Trim(path, "/"), "/")
		if len(parts) == 6 && parts[2] == "credits" && parts[3] == "service-quotes" &&
			(parts[5] == "settle" || parts[5] == "release") {
			out, err := billingWriteRPC("billing_service_quote_finish_internal", map[string]any{
				"p_quote": parts[4], "p_success": parts[5] == "settle"})
			if err != nil {
				return registryError(origin)
			}
			return response(200, out, origin)
		}
		return response(404, map[string]any{"error": "not_found"}, origin)
	}
}

func billingTenants(id identity, manage bool) []string {
	seen := map[string]bool{}
	var tenants []string
	for _, group := range id.Groups {
		parts := strings.Split(group, ":")
		if len(parts) != 3 || parts[0] != "tenant" || parts[1] == "" {
			continue
		}
		if manage && parts[2] != "owner" && parts[2] != "admin" && parts[2] != "billing" {
			continue
		}
		if !seen[parts[1]] {
			seen[parts[1]] = true
			tenants = append(tenants, parts[1])
		}
	}
	return tenants
}

func billingServiceTenants(id identity) []string {
	seen := map[string]bool{}
	var tenants []string
	for _, group := range id.Groups {
		parts := strings.Split(group, ":")
		if len(parts) != 3 || parts[0] != "tenant" || parts[1] == "" ||
			(parts[2] != "owner" && parts[2] != "admin") {
			continue
		}
		if !seen[parts[1]] {
			seen[parts[1]] = true
			tenants = append(tenants, parts[1])
		}
	}
	return tenants
}

type billingServiceInput struct {
	OwnerTenantRef string `json:"owner_tenant_ref"`
	ServiceRef     string `json:"service_ref"`
	Name           string `json:"name"`
	Description    string `json:"description"`
	EndpointRef    string `json:"endpoint_ref"`
	PricingMode    string `json:"pricing_mode"`
	Lifecycle      string `json:"lifecycle"`
}

type billingPriceComponentInput struct {
	MeterCode      string `json:"meter_code"`
	DisplayUnit    string `json:"display_unit"`
	BundleQuantity any    `json:"bundle_quantity"`
	AmountMinor    int64  `json:"amount_minor"`
}

type billingServicePriceInput struct {
	ServiceRef       string                       `json:"service_ref"`
	FixedAmountMinor *int64                       `json:"fixed_amount_minor"`
	Components       []billingPriceComponentInput `json:"components"`
	SourceRef        string                       `json:"source_ref"`
}

type billingServiceQuoteInput struct {
	WalletID   string `json:"wallet_id"`
	ServiceRef string `json:"service_ref"`
	ScopeHash  string `json:"scope_hash"`
	ExpiresAt  string `json:"expires_at"`
}

func billingCanUse(wallet map[string]any, actor string, id identity, manage bool) bool {
	owner := text(wallet["ownerRef"])
	switch text(wallet["ownerKind"]) {
	case "personal":
		return owner == actor
	case "organization":
		for _, tenant := range billingTenants(id, manage) {
			if tenant == owner {
				return true
			}
		}
	}
	return false
}

func billingCreditsRoute(event nuclio.Event, method, path, origin string) nuclio.Response {
	id, err := authenticate(event)
	if err != nil {
		return response(401, map[string]any{"error": "unauthorized"}, origin)
	}
	actor, err := creditsUser(id.Subject)
	if err != nil {
		return response(401, map[string]any{"error": "invalid_subject"}, origin)
	}
	actor = strings.ToLower(actor)
	id.Subject = "re8ch:user:" + actor
	parts := strings.Split(strings.Trim(path, "/"), "/")
	readTenants, manageTenants := billingTenants(id, false), billingTenants(id, true)
	serviceTenants := billingServiceTenants(id)
	switch {
	case method == "GET" && path == "/v1/credits/services":
		out, err := billingReadRPC("billing_services_list", map[string]any{
			"p_actor": actor, "p_tenants": readTenants})
		if err != nil {
			return registryError(origin)
		}
		return response(200, out, origin)
	case method == "POST" && path == "/v1/credits/services":
		var in billingServiceInput
		if json.Unmarshal(event.GetBody(), &in) != nil || in.OwnerTenantRef == "" ||
			in.ServiceRef == "" || in.Name == "" || in.EndpointRef == "" || in.PricingMode == "" {
			return response(400, map[string]any{"error": "invalid_service"}, origin)
		}
		out, err := billingWriteRPC("billing_service_register", map[string]any{
			"p_actor": actor, "p_manage_tenants": serviceTenants, "p_owner_tenant": in.OwnerTenantRef,
			"p_service_ref": in.ServiceRef, "p_name": in.Name, "p_description": in.Description,
			"p_endpoint_ref": in.EndpointRef, "p_pricing_mode": in.PricingMode})
		if err != nil {
			return registryError(origin)
		}
		return response(201, out, origin)
	case method == "PATCH" && path == "/v1/credits/services":
		var in billingServiceInput
		if json.Unmarshal(event.GetBody(), &in) != nil || in.ServiceRef == "" || in.Name == "" ||
			in.EndpointRef == "" || in.PricingMode == "" || in.Lifecycle == "" {
			return response(400, map[string]any{"error": "invalid_service"}, origin)
		}
		out, err := billingWriteRPC("billing_service_update", map[string]any{
			"p_actor": actor, "p_manage_tenants": serviceTenants, "p_service_ref": in.ServiceRef,
			"p_name": in.Name, "p_description": in.Description, "p_endpoint_ref": in.EndpointRef,
			"p_pricing_mode": in.PricingMode, "p_lifecycle": in.Lifecycle})
		if err != nil {
			return registryError(origin)
		}
		return response(200, out, origin)
	case method == "POST" && path == "/v1/credits/service-prices":
		var in billingServicePriceInput
		if json.Unmarshal(event.GetBody(), &in) != nil || in.ServiceRef == "" || in.SourceRef == "" ||
			(in.FixedAmountMinor == nil && len(in.Components) == 0) {
			return response(400, map[string]any{"error": "invalid_service_price"}, origin)
		}
		out, err := billingWriteRPC("billing_service_publish_price", map[string]any{
			"p_actor": actor, "p_manage_tenants": serviceTenants, "p_service_ref": in.ServiceRef,
			"p_fixed_amount_minor": in.FixedAmountMinor, "p_components": in.Components,
			"p_source_ref": in.SourceRef, "p_pricing_admin": pricingAdmin(id)})
		if err != nil {
			return registryError(origin)
		}
		return response(201, out, origin)
	case method == "POST" && path == "/v1/credits/service-health":
		if !pricingAdmin(id) {
			return response(403, map[string]any{"error": "pricing_admin_required"}, origin)
		}
		var in struct {
			ServiceRef string `json:"service_ref"`
			Healthy    *bool  `json:"healthy"`
		}
		if json.Unmarshal(event.GetBody(), &in) != nil || in.ServiceRef == "" || in.Healthy == nil {
			return response(400, map[string]any{"error": "invalid_service_health"}, origin)
		}
		out, err := billingWriteRPC("billing_service_set_health", map[string]any{
			"p_service_ref": in.ServiceRef, "p_healthy": *in.Healthy})
		if err != nil {
			return registryError(origin)
		}
		return response(200, out, origin)
	case method == "POST" && path == "/v1/credits/service-quotes":
		idem := strings.TrimSpace(event.GetHeaderString("Idempotency-Key"))
		if len(idem) < 8 || len(idem) > 100 {
			return response(400, map[string]any{"error": "invalid_idempotency_key"}, origin)
		}
		var in billingServiceQuoteInput
		if json.Unmarshal(event.GetBody(), &in) != nil || in.WalletID == "" || in.ServiceRef == "" ||
			len(in.ScopeHash) != 64 {
			return response(400, map[string]any{"error": "invalid_service_quote"}, origin)
		}
		if _, err := time.Parse(time.RFC3339, in.ExpiresAt); err != nil {
			return response(400, map[string]any{"error": "invalid_service_quote"}, origin)
		}
		out, err := billingWriteRPC("billing_service_quote_reserve_idempotent", map[string]any{
			"p_account": in.WalletID, "p_actor": actor, "p_tenants": manageTenants,
			"p_service_ref": in.ServiceRef, "p_scope_hash": in.ScopeHash, "p_expires": in.ExpiresAt,
			"p_idempotency_key": idem})
		if err != nil {
			var statusErr rpcStatusError
			if errors.As(err, &statusErr) && statusErr.status == 409 {
				return response(409, map[string]any{"error": "quote_idempotency_conflict"}, origin)
			}
			return registryError(origin)
		}
		return response(201, out, origin)
	case method == "POST" && path == "/v1/credits/wallets":
		var in struct {
			OwnerKind string `json:"owner_kind"`
			TenantRef string `json:"tenant_ref"`
		}
		if json.Unmarshal(event.GetBody(), &in) != nil {
			return response(400, map[string]any{"error": "invalid_wallet"}, origin)
		}
		ownerRef := actor
		if in.OwnerKind == "organization" {
			ownerRef = in.TenantRef
			allowed := false
			for _, tenant := range manageTenants {
				if tenant == ownerRef {
					allowed = true
				}
			}
			if !allowed {
				return response(403, map[string]any{"error": "wallet_access_denied"}, origin)
			}
		} else if in.OwnerKind != "personal" || in.TenantRef != "" {
			return response(400, map[string]any{"error": "invalid_wallet"}, origin)
		}
		out, err := billingWriteRPC("billing_wallet_ensure", map[string]any{
			"p_owner_kind": in.OwnerKind, "p_owner_ref": ownerRef})
		if err != nil {
			return registryError(origin)
		}
		return response(201, out, origin)
	case method == "GET" && path == "/v1/credits/wallets":
		out, err := billingReadRPC("billing_wallets", map[string]any{
			"p_actor": actor, "p_tenants": readTenants})
		if err != nil {
			return registryError(origin)
		}
		return response(200, out, origin)
	case method == "GET" && len(parts) == 5 && parts[2] == "wallets" && parts[4] == "history":
		out, err := billingReadRPC("billing_wallet_history", map[string]any{
			"p_account": parts[3], "p_actor": actor, "p_tenants": readTenants, "p_limit": 50})
		if err != nil {
			return registryError(origin)
		}
		return response(200, out, origin)
	case method == "GET" && len(parts) == 4 && parts[2] == "rates":
		out, err := billingReadRPC("billing_rate", map[string]any{"p_currency": parts[3]})
		if err != nil {
			return registryError(origin)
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
		out, err := billingWriteRPC("billing_publish_rate", map[string]any{
			"p_currency": in.Currency, "p_numerator": in.Numerator,
			"p_denominator": in.Denominator, "p_source_ref": in.SourceRef,
			"p_effective_at": in.EffectiveAt})
		if err != nil {
			return registryError(origin)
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
		out, err := billingWriteRPC("billing_publish_service_price", map[string]any{
			"p_service_ref": in.ServiceRef, "p_amount": in.Amount,
			"p_source_ref": in.SourceRef, "p_effective_at": in.EffectiveAt})
		if err != nil {
			return registryError(origin)
		}
		return response(201, out, origin)
	case method == "POST" && path == "/v1/credits/topups":
		return billingCreditsCreateTopup(event, id, actor, origin)
	case method == "POST" && path == "/v1/credits/quotes":
		var in creditsQuoteInput
		if json.Unmarshal(event.GetBody(), &in) != nil || in.WalletID == "" ||
			in.ServiceRef == "" || in.ScopeHash == "" {
			return response(400, map[string]any{"error": "invalid_quote"}, origin)
		}
		if in.Kind == "custom" && !pricingAdmin(id) {
			return response(403, map[string]any{"error": "pricing_admin_required"}, origin)
		}
		out, err := billingWriteRPC("billing_quote_create", map[string]any{
			"p_account": in.WalletID, "p_actor": actor, "p_tenants": manageTenants,
			"p_service": in.ServiceRef, "p_kind": in.Kind, "p_scope_hash": in.ScopeHash,
			"p_amount": in.Amount, "p_expires": in.ExpiresAt, "p_reason": in.Reason,
			"p_pricing_admin": pricingAdmin(id)})
		if err != nil {
			return registryError(origin)
		}
		return response(201, out, origin)
	case method == "POST" && len(parts) == 5 && parts[2] == "quotes" && parts[4] == "accept":
		out, err := billingWriteRPC("billing_quote_accept", map[string]any{
			"p_quote": parts[3], "p_actor": actor, "p_tenants": manageTenants})
		if err != nil {
			return registryError(origin)
		}
		return response(200, out, origin)
	default:
		return response(404, map[string]any{"error": "not_found"}, origin)
	}
}

func billingCreditsCreateTopup(event nuclio.Event, id identity, actor, origin string) nuclio.Response {
	idem := strings.TrimSpace(event.GetHeaderString("Idempotency-Key"))
	if len(idem) < 8 || len(idem) > 100 {
		return response(400, map[string]any{"error": "invalid_idempotency_key"}, origin)
	}
	var in creditsTopupInput
	if json.Unmarshal(event.GetBody(), &in) != nil || in.WalletID == "" || in.AmountMinor <= 0 {
		return response(400, map[string]any{"error": "invalid_topup"}, origin)
	}
	in.Currency = strings.ToUpper(in.Currency)
	if in.Currency != "CNY" || in.Connector != "wechatpay" {
		return response(400, map[string]any{"error": "unsupported_currency_connector"}, origin)
	}
	wallet, err := billingReadRPC("billing_wallet_get", map[string]any{"p_account": in.WalletID})
	if err != nil {
		return registryError(origin)
	}
	if !billingCanUse(wallet, actor, id, true) {
		return response(403, map[string]any{"error": "wallet_access_denied"}, origin)
	}
	order, err := billingWriteRPC("billing_topup_prepare", map[string]any{
		"p_tenant_id": tenantID, "p_account": in.WalletID, "p_payer_subject": id.Subject,
		"p_amount_minor": in.AmountMinor, "p_currency": in.Currency, "p_idempotency_key": idem})
	if err != nil {
		return registryError(origin)
	}
	orderID := text(order["orderId"])
	if orderID == "" {
		return registryError(origin)
	}
	return nativeWechatTopup(orderID, origin)
}

func billingCreditsEnabled() bool { return os.Getenv("BILLING_CREDITS_ENABLED") == "true" }
