package main

import (
	"net/http"
	"net/url"
	"regexp"
	"time"
)

var paypalAccountID = regexp.MustCompile("^[2-9A-HJ-NP-Z]{13}$")

// The deployment must attest the merchant/app pairing. PayPal OAuth
// identifies the app, not the merchant account that provisioned it.
func (m softwareMerchant) paypalMerchantToken() (string, error) {
	app := env("SOFTWARE_PAYPAL_APP_ID", "")
	if app == "" || m.ID != env("SOFTWARE_PAYPAL_MERCHANT", "") || m.Sandbox || m.Provider != "paypal" || paypalURL != "https://api-m.paypal.com" || !paypalAccountID.MatchString(m.ID) {
		return "", errEvidence
	}
	return paypalTokenForApp(app)
}

func sirenPayPalPlan(v map[string]any, plan, product string) bool {
	cycles, _ := v["billing_cycles"].([]any)
	if v["id"] != plan || v["product_id"] != product || v["status"] != "ACTIVE" || v["quantity_supported"] != false || len(cycles) != 1 {
		return false
	}
	cycle := object(cycles[0])
	freq := object(cycle["frequency"])
	scheme := object(cycle["pricing_scheme"])
	if cycle["tenure_type"] != "REGULAR" || cycle["total_cycles"] != float64(0) || freq["interval_unit"] != "MONTH" || freq["interval_count"] != float64(1) || scheme["tiers"] != nil {
		return false
	}
	amount, currency, err := paypalAmount(map[string]any{"amount": scheme["fixed_price"]})
	if err != nil || amount != 900 || currency != "USD" {
		return false
	}
	prefs := object(v["payment_preferences"])
	if prefs["auto_bill_outstanding"] != false || prefs["payment_failure_threshold"] != float64(1) {
		return false
	}
	if fee, ok := prefs["setup_fee"]; ok {
		n, c, e := paypalAmount(map[string]any{"amount": fee})
		if e != nil || n != 0 || c != "USD" {
			return false
		}
	}
	if taxes, ok := v["taxes"]; ok {
		rate := text(object(taxes)["percentage"])
		if rate != "0" && rate != "0.0" && rate != "0.00" {
			return false
		}
	}
	return true
}

func (m softwareMerchant) paypalSirenToken(plan string) (string, error) {
	product := env("SOFTWARE_PAYPAL_SIREN_PRODUCT", "")
	if plan == "" || plan != env("SOFTWARE_PAYPAL_SIREN_PLAN", "") || product == "" {
		return "", errEvidence
	}
	token, err := m.paypalMerchantToken()
	if err != nil {
		return "", err
	}
	v, err := paypalJSON(http.MethodGet, "/v1/billing/plans/"+url.PathEscape(plan), token, "", nil)
	if err != nil || !sirenPayPalPlan(v, plan, product) {
		return "", errEvidence
	}
	return token, nil
}

// PayPal's subscriber.payer_id is read-only. Bind the approved payer against
// the provider's actual subscription, never a payer supplied by a browser.
func (e softwareEvidence) activePayPalSubscription() (map[string]any, error) {
	token, err := e.merchant.paypalSirenToken(env("SOFTWARE_PAYPAL_SIREN_PLAN", ""))
	if err != nil {
		return nil, err
	}
	sub, err := paypalJSON(http.MethodGet, "/v1/billing/subscriptions/"+url.PathEscape(e.subscription), token, "", nil)
	payer := text(object(sub["subscriber"])["payer_id"])
	if err != nil || sub["id"] != e.subscription || sub["status"] != "ACTIVE" || sub["plan_id"] != env("SOFTWARE_PAYPAL_SIREN_PLAN", "") ||
		sub["plan_overridden"] == true || !paypalAccountID.MatchString(payer) || payer == e.merchant.ID || !softwareID.MatchString(text(sub["custom_id"])) {
		return nil, errEvidence
	}
	return sub, nil
}

func (m softwareMerchant) paypalContractToken(b softwareBill) (string, error) {
	if b.Mode != "subscription" || !softwareID.MatchString(b.Contract) || b.Contract != b.ID || !paypalAccountID.MatchString(b.Customer) || b.Customer == m.ID || b.Expires <= time.Now().Unix() || env("SOFTWARE_PAYPAL_WEBHOOK_ID", "") == "" {
		return "", errEvidence
	}
	return m.paypalSirenToken(b.Plan)
}
