package main

import (
	"fmt"
	"net/http"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

func usageCheckout(event nuclio.Event, id identity, tenant, origin string) nuclio.Response {
	if env("SOFTWARE_USAGE_CHECKOUT", "") != "enabled" {
		return softwareError(404, "not_found", origin)
	}
	if !strings.HasPrefix(event.GetHeaderString("Authorization"), "Bearer ") {
		return softwareError(401, "bearer_required", origin)
	}
	var req struct {
		ID string `json:"obligation_id"`
	}
	if !decodeSoftwareRequest(event.GetBody(), &req) || !softwareID.MatchString(req.ID) {
		return softwareError(400, "invalid_obligation", origin)
	}
	args := map[string]any{"p_obligation": req.ID, "p_tenant": tenant, "p_payer": id.Subject}
	row, err := rpc(rwURL, "siren_usage_checkout", args)
	if err != nil {
		return softwareError(503, "statement_unavailable", origin)
	}
	m := liveMerchant(text(row["provider"]))
	b := softwareBill{ID: req.ID, Contract: req.ID, Tenant: tenant, Payer: id.Subject, Mode: "usage", Provider: m.Provider, Merchant: m.ID, Customer: text(row["provider_customer"]), Revision: text(row["revision"]), AmountUSDMinor: int64Number(row["amount_minor"]), Period: text(row["period_start"]), Closeout: text(row["evidence_sha256"]), Expires: epoch(row["checkout_expires"]).Unix()}
	ttl := time.Until(time.Unix(b.Expires, 0))
	if row["obligation"] != req.ID || row["tenant"] != tenant || row["payer"] != id.Subject || row["merchant"] != m.ID || row["currency"] != "USD" || text(row["signed_contract"]) == "" || b.Customer == "" || b.validate() != nil || b.AmountUSDMinor > 2000 || (b.Revision != sirenMonthly && b.Revision != sirenUsage) || ttl <= 0 || ttl > 4*time.Hour {
		return softwareError(404, "not_found", origin)
	}
	a := checkoutApproval{text(row["provider_id"]), text(row["approval_url"])}
	if a == (checkoutApproval{}) {
		if ttl < 31*time.Minute {
			return softwareError(503, "reconciliation_required", origin)
		}
		if m.Provider == "stripe" {
			if env("SOFTWARE_USAGE_STRIPE_SIGNING_SECRET", "") == "" || !strings.HasPrefix(b.Customer, "cus_") {
				return softwareError(503, "stripe_not_configured", origin)
			}
			a, err = m.stripe(b)
		} else {
			if env("SOFTWARE_USAGE_PAYPAL_WEBHOOK_ID", "") == "" || !paypalAccountID.MatchString(b.Customer) {
				return softwareError(503, "paypal_not_configured", origin)
			}
			a, err = m.paypalUsage(b)
		}
		if err != nil || !m.valid(a, b.Mode) {
			return softwareError(502, "checkout_unavailable", origin)
		}
		args["p_provider_id"], args["p_approval_url"] = a.ProviderID, a.URL
		saved, err := rpc(rwURL, "siren_usage_save", args)
		if err != nil || saved["saved"] != true {
			return softwareError(503, "reconciliation_required", origin)
		}
	}
	if !m.valid(a, b.Mode) {
		return softwareError(503, "invalid_approval", origin)
	}
	return response(200, map[string]any{"environment": "live", "status": "approval_required", "provider": m.Provider, "provider_id": a.ProviderID, "approval_url": a.URL, "amount_minor": b.AmountUSDMinor, "currency": "USD"}, origin)
}

func (m softwareMerchant) paypalUsage(b softwareBill) (checkoutApproval, error) {
	token, err := m.paypalMerchantToken()
	if err != nil {
		return checkoutApproval{}, err
	}
	unit := map[string]any{"reference_id": b.ID, "custom_id": b.ID, "invoice_id": b.ID, "description": "Siren Observer usage", "payee": map[string]string{"merchant_id": m.ID}, "amount": map[string]string{"currency_code": "USD", "value": fmt.Sprintf("%d.%02d", b.AmountUSDMinor/100, b.AmountUSDMinor%100)}}
	ctx := map[string]string{"shipping_preference": "NO_SHIPPING", "user_action": "PAY_NOW", "return_url": softwareReturn, "cancel_url": softwareReturn}
	result, err := paypalJSON(http.MethodPost, "/v2/checkout/orders", token, b.ID, map[string]any{"intent": "CAPTURE", "purchase_units": []any{unit}, "payment_source": map[string]any{"paypal": map[string]any{"experience_context": ctx}}})
	if err != nil {
		return checkoutApproval{}, err
	}
	return checkoutApproval{text(result["id"]), paypalApprovalURL(result)}, nil
}
