package main

import (
	"net/url"
	"slices"
	"strings"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

const sirenService = "siren-observer/observability.v1"
const sirenMonthly = "siren-monthly-v1"
const sirenUsage = "siren-usage-v1"

func softwareError(status int, reason, origin string) nuclio.Response {
	return response(status, map[string]any{"error": reason}, origin)
}

// Each database independently checks the same signed period and customer.
// A preflight response can only start checkout, never grant access.
func softwareQuotaState(tenant, payer, plan string, proof map[string]any, reference string) (bool, error) {
	if !softwareID.MatchString(text(proof["quota_id"])) || !softwareID.MatchString(text(proof["obligation_id"])) {
		return false, nil
	}
	args := map[string]any{"p_tenant": tenant, "p_payer": payer, "p_plan": plan, "p_proof": proof, "p_reference": nil}
	field := "allowed"
	if reference != "" {
		args["p_reference"] = reference
		field = "checkout_ready"
	}
	result, err := rpc(rwURL, "software_quota_state", args)
	return result[field] == true, err
}

func consumerQuota(id identity, tenant, plan string) (map[string]any, error) {
	actor, err := creditsUser(id.Subject)
	if err != nil {
		return nil, err
	}
	return billingReadRPC("siren_consumer_quota", map[string]any{"p_actor": actor, "p_tenants": billingTenants(id, false), "p_tenant": tenant, "p_plan": plan})

}

func readSoftwareAccess(event nuclio.Event, id identity, tenant, origin string) nuclio.Response {
	if env("SOFTWARE_LIVE_CHECKOUT", "") != "enabled" {
		return response(200, map[string]bool{"allowed": false}, origin)
	}

	u, err := url.Parse(event.GetURL())
	if err != nil {
		return softwareError(400, "invalid_query", origin)
	}
	service, plan := u.Query().Get("service"), u.Query().Get("plan")
	if service != sirenService || (plan != sirenMonthly && plan != sirenUsage) {
		return softwareError(400, "unknown_offer", origin)
	}
	quota, err := consumerQuota(id, tenant, plan)
	allowed := quota["allowed"] == true
	if err == nil && allowed {
		allowed, err = softwareQuotaState(tenant, id.Subject, plan, object(quota["proof"]), "")
	}
	if err != nil {
		return softwareError(503, "access_unavailable", origin)
	}
	return response(200, map[string]bool{"allowed": allowed}, origin)
}

// The calling software supplier must never inherit the consumer's identity.
func providerAccess(event nuclio.Event, id identity, origin string) nuclio.Response {
	if env("SOFTWARE_LIVE_CHECKOUT", "") != "enabled" {
		return response(200, map[string]bool{"allowed": false}, origin)
	}

	actor, err := creditsUser(id.Subject)
	tenants := billingTenants(id, true)
	if err != nil || !strings.HasPrefix(event.GetHeaderString("Authorization"), "Bearer ") || !slices.Contains(tenants, "siren-observer") {
		return softwareError(403, "provider_required", origin)
	}
	var in struct{ Tenant, Payer, Service, Plan string }
	if !decodeSoftwareRequest(event.GetBody(), &in) || in.Tenant == "" || !strings.HasPrefix(in.Payer, "re8ch:user:") || in.Service != sirenService || (in.Plan != sirenMonthly && in.Plan != sirenUsage) {
		return softwareError(400, "invalid_access_request", origin)
	}
	if _, err := creditsUser(in.Payer); err != nil {
		return softwareError(400, "invalid_payer", origin)
	}
	denied := response(200, map[string]bool{"allowed": false}, origin)
	// A paid subscription alone is insufficient without dedicated usage consent.
	result, err := billingReadRPC("siren_software_quota", map[string]any{"p_actor": actor, "p_tenants": tenants, "p_tenant": in.Tenant, "p_payer": in.Payer, "p_plan": in.Plan})
	if err != nil {
		return softwareError(503, "quota_unavailable", origin)
	}
	if result["allowed"] != true || result["tenant"] != in.Tenant || result["payer"] != in.Payer || result["plan"] != in.Plan || !softwareID.MatchString(text(result["quota_id"])) || !softwareID.MatchString(text(result["obligation_id"])) {
		return denied
	}
	proof := object(result["proof"])
	if proof["quota_id"] != result["quota_id"] || proof["obligation_id"] != result["obligation_id"] {
		return denied
	}
	allowed, err := softwareQuotaState(in.Tenant, in.Payer, in.Plan, proof, "")
	if err != nil {
		return softwareError(503, "access_unavailable", origin)
	}
	if !allowed {
		return denied
	}
	return response(200, map[string]any{"allowed": true, "service": in.Service, "tenant": in.Tenant, "payer": in.Payer, "plan": in.Plan, "quota_id": result["quota_id"], "obligation_id": result["obligation_id"]}, origin)
}

func liveMerchant(provider string) softwareMerchant {
	if provider == "stripe" {
		return softwareMerchant{ID: env("SOFTWARE_STRIPE_ACCOUNT", ""), Provider: provider, StripeKey: env("SOFTWARE_STRIPE_RESTRICTED_KEY", "")}
	}
	if provider == "paypal" && paypalURL == "https://api-m.paypal.com" {
		return softwareMerchant{ID: env("SOFTWARE_PAYPAL_MERCHANT", ""), Provider: provider}
	}
	return softwareMerchant{}
}

func contractCheckout(event nuclio.Event, id identity, tenant, origin string) nuclio.Response {
	if env("SOFTWARE_LIVE_CHECKOUT", "") != "enabled" {
		return softwareError(404, "not_found", origin)
	}
	if !strings.HasPrefix(event.GetHeaderString("Authorization"), "Bearer ") {
		return softwareError(401, "bearer_required", origin)
	}
	var in struct{ Reference string }
	if !decodeSoftwareRequest(event.GetBody(), &in) || !softwareID.MatchString(in.Reference) {
		return softwareError(400, "invalid_contract_reference", origin)
	}
	record, err := rpc(rwURL, "software_contract_checkout", map[string]any{"p_reference": in.Reference, "p_tenant": tenant, "p_payer": id.Subject})
	if err != nil {
		return softwareError(503, "contract_unavailable", origin)
	}
	merchant := liveMerchant(text(record["provider"]))
	bill := softwareBill{Tenant: tenant, Payer: id.Subject, ID: in.Reference, Revision: sirenMonthly, Provider: merchant.Provider, Merchant: merchant.ID, Mode: "subscription", Plan: text(record["provider_plan"]), Contract: in.Reference, Customer: text(record["customer"])}
	if record["merchant"] != merchant.ID || bill.validate() != nil || bill.Customer == "" || record["plan"] != sirenMonthly || record["service"] != sirenService || record["amount_minor"] != float64(900) || record["currency"] != "USD" {
		return softwareError(404, "not_found", origin)
	}
	quota, err := consumerQuota(id, tenant, sirenMonthly)
	if err != nil {
		return softwareError(503, "quota_unavailable", origin)
	}
	if quota["allowed"] != true || quota["merchant"] != merchant.ID || quota["provider"] != merchant.Provider ||
		quota["provider_customer"] != bill.Customer || text(record["signed_contract"]) == "" || quota["signed_contract"] != record["signed_contract"] {
		return softwareError(404, "not_found", origin)
	}
	ready, err := softwareQuotaState(tenant, id.Subject, sirenMonthly, object(quota["proof"]), in.Reference)
	if err != nil {
		return softwareError(503, "contract_unavailable", origin)
	}
	if !ready {
		return softwareError(404, "not_found", origin)
	}
	bill.Expires = epoch(record["checkout_expires"]).Unix()
	var approval checkoutApproval
	if merchant.Provider == "paypal" {
		if bill.Plan != env("SOFTWARE_PAYPAL_SIREN_PLAN", "") {
			return softwareError(503, "paypal_not_configured", origin)
		}
		approval, err = merchant.paypal(bill)
	} else {
		if env("SOFTWARE_STRIPE_SIGNING_SECRET", "") == "" || !strings.HasPrefix(bill.Customer, "cus_") {
			return softwareError(503, "stripe_not_configured", origin)
		}
		approval, err = merchant.stripe(bill)
	}
	if err != nil || !merchant.valid(approval, bill.Mode) {
		return softwareError(502, "checkout_unavailable", origin)
	}
	return response(200, map[string]any{"environment": "live", "status": "approval_required", "provider": merchant.Provider, "approval_url": approval.URL, "provider_id": approval.ProviderID}, origin)
}
