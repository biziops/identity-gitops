package main

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"time"
)

// Only a server-side reservation may supply these fields. A closed usage bill
// is a fiat receivable, never a conversion of Credit atoms or raw observations.
type softwareBill struct {
	Expires                                               int64
	Contract, Customer                                    string
	Tenant, Payer, Merchant, ID, Revision, Provider, Mode string
	AmountUSDMinor                                        int64
	Plan, Period, Closeout                                string
}

type checkoutApproval struct{ ProviderID, URL string }

// Reserve must atomically pin the merchant, provider and immutable pricing
// revision to one obligation and return the saved approval on replay.
// An ambiguous provider timeout must be reconciled before the retry window ends.
type softwareReservations interface {
	Reserve(tenant, payer, obligation string) (softwareBill, checkoutApproval, error)
	SaveApproval(softwareBill, checkoutApproval) error
}

type softwareMerchant struct {
	ID, Provider, StripeKey string
	Sandbox                 bool
}

var invalidBill = errors.New("invalid software receivable")
var invalidApproval = errors.New("invalid checkout approval")
var providerPlan = regexp.MustCompile("^(price_[a-zA-Z0-9]+|P-[A-Z0-9]+)$")

func (b softwareBill) reference() string {
	if b.Contract != "" {
		return b.Contract
	}
	raw, _ := json.Marshal([]string{b.Tenant, b.Merchant, b.Payer, b.ID, b.Revision, b.Provider})
	hash := sha256.Sum256(raw)
	return "sw_" + base64.RawURLEncoding.EncodeToString(hash[:24])
}

func (b softwareBill) validate() error {
	for _, v := range []string{b.Tenant, b.Payer, b.Merchant, b.ID, b.Revision} {
		if strings.TrimSpace(v) == "" {
			return invalidBill
		}
	}
	if b.Provider != "stripe" && b.Provider != "paypal" {
		return invalidBill
	}
	switch b.Mode {
	case "subscription":
		if b.AmountUSDMinor != 0 || b.Period != "" || b.Closeout != "" || !providerPlan.MatchString(b.Plan) || (b.Provider == "stripe") != strings.HasPrefix(b.Plan, "price_") {
			return invalidBill
		}
		return nil
	case "usage":
		if strings.TrimSpace(b.Closeout) == "" || strings.TrimSpace(b.Period) == "" {
			return invalidBill
		}
	case "one_off", "milestone":
		if b.Closeout != "" || b.Period != "" {
			return invalidBill
		}
	default:
		return invalidBill
	}
	if b.Plan != "" || b.AmountUSDMinor < 1 || b.AmountUSDMinor > 99999999 || (b.Provider == "stripe" && b.AmountUSDMinor < 50) {
		return invalidBill
	}
	return nil
}

func (m softwareMerchant) checkout(store softwareReservations, tenant, payer, obligation string) (checkoutApproval, error) {
	var none checkoutApproval
	b, prior, err := store.Reserve(tenant, payer, obligation)
	if err != nil {
		return none, err
	}
	if b.validate() != nil || b.Merchant != m.ID || b.Provider != m.Provider || b.Tenant != tenant || b.Payer != payer || b.ID != obligation {
		return none, invalidBill
	}
	if prior != (checkoutApproval{}) {
		if !m.valid(prior, b.Mode) {
			return none, invalidApproval
		}
		return prior, nil
	}
	var approval checkoutApproval
	if b.Provider == "stripe" {
		approval, err = m.stripe(b)
	} else {
		approval, err = m.paypal(b)
	}
	if err != nil {
		return none, err
	}
	if !m.valid(approval, b.Mode) {
		return none, invalidApproval
	}
	if err = store.SaveApproval(b, approval); err != nil {
		return none, err
	}
	return approval, nil
}

func (m softwareMerchant) valid(a checkoutApproval, mode string) bool {
	u, err := url.Parse(a.URL)
	if err != nil || a.ProviderID == "" || u.Scheme != "https" || u.User != nil {
		return false
	}
	if m.Provider == "stripe" {
		prefix := "cs_live_"
		if m.Sandbox {
			prefix = "cs_test_"
		}
		return u.Host == "checkout.stripe.com" && strings.HasPrefix(a.ProviderID, prefix) && u.Path == "/c/pay/"+a.ProviderID
	}
	host := "www.paypal.com"
	if m.Sandbox {
		host = "www.sandbox.paypal.com"
	}
	if u.Host != host || !validPayPalApprovalURL(a.URL) {
		return false
	}
	if mode == "subscription" {
		return strings.HasPrefix(a.ProviderID, "I-") && u.Path == "/webapps/billing/subscriptions" && u.Query().Get("ba_token") != ""
	}
	return u.Path == "/checkoutnow" && u.Query().Get("token") == a.ProviderID
}

const softwareReturn = "https://auth.re8ch.com/#billing"

func (m softwareMerchant) stripe(b softwareBill) (checkoutApproval, error) {
	var a checkoutApproval
	key := m.StripeKey
	mode := "live"
	if m.Sandbox {
		mode = "test"
	}
	if !strings.HasPrefix(key, "rk_"+mode+"_") {
		return a, errors.New("restricted Stripe key required for selected environment")
	}
	ref := b.reference()
	form := url.Values{"success_url": {softwareReturn}, "cancel_url": {softwareReturn}, "client_reference_id": {ref}, "metadata[obligation]": {ref}, "line_items[0][quantity]": {"1"}}
	if b.Mode == "subscription" {
		form.Set("mode", "subscription")
		if b.Contract != "" {
			remaining := time.Until(time.Unix(b.Expires, 0))
			if remaining < 31*time.Minute || remaining > 24*time.Hour {
				return a, invalidBill
			}
			form.Set("expires_at", fmt.Sprint(b.Expires))
			form.Set("customer", b.Customer)
			form.Set("metadata[provider_plan]", b.Plan)
		}
		form.Set("line_items[0][price]", b.Plan)
		form.Set("subscription_data[metadata][obligation]", ref)
	} else {
		form.Set("mode", "payment")
		form.Set("payment_intent_data[metadata][obligation]", ref)
		if !m.Sandbox && b.Mode == "usage" {
			if b.Contract == "" || b.Customer == "" || b.AmountUSDMinor < 50 || b.AmountUSDMinor > 2000 {
				return a, invalidBill
			}
			form.Set("customer", b.Customer)
			form.Set("expires_at", fmt.Sprint(b.Expires))
			form.Set("metadata[usage_obligation]", ref)
			form.Set("line_items[0][price]", "price_1UpcVbIKuwqUGLEpdYKtZ1PA")
			form.Set("line_items[0][quantity]", fmt.Sprint(b.AmountUSDMinor))
		} else {
			form.Set("line_items[0][price_data][currency]", "usd")
			form.Set("line_items[0][price_data][unit_amount]", fmt.Sprint(b.AmountUSDMinor))
			form.Set("line_items[0][price_data][product_data][name]", "Software services · "+b.Mode)
		}
	}
	req, err := http.NewRequest(http.MethodPost, "https://api.stripe.com/v1/checkout/sessions", strings.NewReader(form.Encode()))
	if err != nil {
		return a, err
	}
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("Idempotency-Key", ref)
	res, err := httpClient.Do(req)
	if err != nil {
		return a, err
	}
	defer res.Body.Close()
	var session struct {
		ID, URL   string
		Reference string `json:"client_reference_id"`
		Live      bool   `json:"livemode"`
	}
	if res.StatusCode != 200 || json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&session) != nil || session.Reference != ref || session.Live == m.Sandbox {
		return a, invalidApproval
	}
	return checkoutApproval{session.ID, session.URL}, nil
}

func (m softwareMerchant) paypal(b softwareBill) (checkoutApproval, error) {
	var a checkoutApproval
	base := "https://api-m.paypal.com"
	if m.Sandbox {
		base = "https://api-m.sandbox.paypal.com"
	}
	if paypalURL != base {
		return a, errors.New("PayPal environment mismatch")
	}
	ref := b.reference()
	var result map[string]any
	var err error
	if b.Mode == "subscription" {
		var token string
		var e error
		if m.Sandbox {
			token, e = paypalAccessToken()
		} else {
			token, e = m.paypalContractToken(b)
		}
		if e != nil {
			return a, e
		}
		result, err = paypalJSON(http.MethodPost, "/v1/billing/subscriptions", token, ref, map[string]any{
			"plan_id": b.Plan, "custom_id": ref, "application_context": map[string]any{"shipping_preference": "NO_SHIPPING", "user_action": "SUBSCRIBE_NOW", "return_url": softwareReturn, "cancel_url": softwareReturn},
		})
		if !m.Sandbox && err == nil {
			payer := text(object(result["subscriber"])["payer_id"])
			if result["status"] != "APPROVAL_PENDING" || (result["plan_id"] != nil && result["plan_id"] != b.Plan) || (result["custom_id"] != nil && result["custom_id"] != ref) || (payer != "" && payer != b.Customer) {
				return a, invalidApproval
			}
		}
	} else {
		result, err = startPayPalOrder(ref, createInput{BusinessReference: ref, AmountMinor: b.AmountUSDMinor, Currency: "USD", Connector: "paypal"}, identity{Subject: b.Payer}, b.Tenant, ref)
	}
	if err != nil {
		return a, err
	}
	return checkoutApproval{text(result["id"]), paypalApprovalURL(result)}, nil
}
