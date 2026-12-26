package main

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
	stripehook "github.com/stripe/stripe-go/v84/webhook"
)

var errEvidence = errors.New("unconfirmed software payment evidence")

type softwareEvidence struct {
	merchant                                          softwareMerchant
	event, kind, subscription, charge, customer, plan string
	amount                                            int64
	start, end                                        time.Time
}

func (e softwareEvidence) write(name string, fields map[string]any) (map[string]any, error) {
	fields["p_provider"] = e.merchant.Provider
	fields["p_merchant"] = e.merchant.ID
	fields["p_subscription"] = e.subscription
	return rpcWithRole(rwURL, jwtSecret, "software_event_writer", "payment", name, fields)
}

func acceptedEvidence(result map[string]any, err error) error {
	if err != nil {
		return err
	}
	if result["result"] != "accepted" && result["result"] != "replay" {
		return errEvidence
	}
	return nil
}

func (e softwareEvidence) claim(ref, checkout string) error {
	if !softwareID.MatchString(ref) || checkout == "" || e.subscription == "" || e.customer == "" || e.plan == "" {
		return errEvidence
	}
	return acceptedEvidence(e.write("software_access_claim", map[string]any{
		"p_reference": ref, "p_customer": e.customer, "p_provider_plan": e.plan, "p_checkout": checkout,
	}))
}

func (e softwareEvidence) record() error {
	if e.event == "" || e.start.IsZero() || e.end.IsZero() || e.end.Before(e.start) {
		return errEvidence
	}
	if e.kind != "refunded" && e.subscription == "" {
		return errEvidence
	}
	if e.kind != "cancelled" && e.charge == "" {
		return errEvidence
	}
	binding, err := e.write("software_access_binding", map[string]any{"p_charge": e.charge})
	if err != nil || binding["currency"] != "USD" || text(binding["subscription"]) == "" {
		return errEvidence
	}
	if e.kind == "refunded" {
		// Refunds contain the original charge, not necessarily a subscription.
		e.subscription = text(binding["subscription"])
	} else if binding["subscription"] != e.subscription || e.customer == "" || binding["customer"] != e.customer {
		return errEvidence
	}
	if e.kind == "paid" && (e.amount <= 0 || binding["amount_minor"] != float64(e.amount) || e.plan == "" || binding["provider_plan"] != e.plan || binding["period_months"] != float64(1) || !e.end.After(e.start) || e.end.Sub(e.start) > 32*24*time.Hour) {
		return errEvidence
	}
	return acceptedEvidence(e.write("software_access_event", map[string]any{
		"p_event": e.event, "p_kind": e.kind, "p_charge": e.charge, "p_start": e.start,
		"p_end": e.end, "p_amount_minor": e.amount, "p_currency": "USD",
	}))
}

func softwareWebhook(event nuclio.Event, provider string) nuclio.Response {
	provider, usage := strings.CutPrefix(provider, "usage/")
	m := liveMerchant(provider)
	if m.ID == "" {
		return softwareError(503, "merchant_unconfigured", "")
	}
	raw := event.GetBody()
	var envelope map[string]any
	if json.Unmarshal(raw, &envelope) != nil || text(envelope["id"]) == "" {
		return softwareError(400, "invalid_event", "")
	}
	e := softwareEvidence{merchant: m, event: text(envelope["id"])}
	var err error
	if provider == "stripe" {
		secret := env("SOFTWARE_STRIPE_SIGNING_SECRET", "")
		if usage {
			secret = env("SOFTWARE_USAGE_STRIPE_SIGNING_SECRET", "")
		}
		if secret == "" {
			return softwareError(503, "destination_unconfigured", "")
		}
		if stripehook.ValidatePayload(raw, event.GetHeaderString("Stripe-Signature"), secret) != nil || envelope["livemode"] != true ||
			(text(envelope["account"]) != "" && envelope["account"] != m.ID) {
			return softwareError(401, "invalid_signature_or_account", "")
		}
		if usage {
			err = e.usageEvent(text(envelope["type"]), object(object(envelope["data"])["object"]))
		} else {
			err = e.stripeEvent(text(envelope["type"]), object(object(envelope["data"])["object"]))
		}
	} else {
		hook := env("SOFTWARE_PAYPAL_WEBHOOK_ID", "")
		if usage {
			hook = env("SOFTWARE_USAGE_PAYPAL_WEBHOOK_ID", "")
		}
		if hook == "" {
			return softwareError(503, "destination_unconfigured", "")
		}
		token, tokenErr := m.paypalMerchantToken()
		if tokenErr != nil {
			return softwareError(503, "verification_unavailable", "")
		}
		ok, verifyErr := verifyPayPalDestination(event, envelope, hook, token)
		if verifyErr != nil {
			return softwareError(503, "verification_unavailable", "")
		}
		if !ok {
			return softwareError(401, "invalid_signature", "")
		}
		if usage {
			err = e.usageEvent(text(envelope["event_type"]), object(envelope["resource"]))
		} else {
			err = e.paypalEvent(text(envelope["event_type"]), object(envelope["resource"]), text(envelope["create_time"]))
		}
	}
	// A payment may arrive before the contract claim. Only acknowledge durable
	// acceptance, an exact replay, or an unrelated event type.
	if err != nil {
		return softwareError(503, "software_event_unconfirmed", "")
	}
	return response(200, map[string]bool{"received": true}, "")
}

func epoch(v any) time.Time {
	n, _ := v.(float64)
	if n <= 0 || n != float64(int64(n)) {
		return time.Time{}
	}
	return time.Unix(int64(n), 0).UTC()
}

func invoicePaymentID(v map[string]any) string {
	if id := text(v["payment_intent"]); id != "" {
		return id
	}
	payments := object(v["payments"])
	rows, _ := payments["data"].([]any)
	if len(rows) != 1 || payments["has_more"] == true || object(rows[0])["status"] != "paid" {
		return ""
	}
	return text(object(object(rows[0])["payment"])["payment_intent"])
}

func invoiceSub(v map[string]any) string {
	if id := text(v["subscription"]); id != "" {
		return id
	}
	return text(object(object(v["parent"])["subscription_details"])["subscription"])
}

// Recent Stripe invoices omit the payments collection unless expanded.
func (e softwareEvidence) expandedPayment(id string) string {
	if !strings.HasPrefix(id, "in_") || !strings.HasPrefix(e.merchant.StripeKey, "rk_live_") {
		return ""
	}
	req, err := http.NewRequest(http.MethodGet, "https://api.stripe.com/v1/invoices/"+url.PathEscape(id)+"?expand[]=payments", nil)
	if err != nil {
		return ""
	}
	req.Header.Set("Authorization", "Bearer "+e.merchant.StripeKey)
	res, err := httpClient.Do(req)
	if err != nil {
		return ""
	}
	defer res.Body.Close()
	var v map[string]any
	if res.StatusCode != 200 || json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&v) != nil || v["id"] != id || v["livemode"] != true || v["customer"] != e.customer || v["currency"] != "usd" || v["status"] != "paid" || invoiceSub(v) != e.subscription || int64Number(v["amount_paid"]) != e.amount {
		return ""
	}
	return invoicePaymentID(v)
}

func (e softwareEvidence) stripeEvent(kind string, v map[string]any) error {
	e.customer = text(v["customer"])
	switch kind {
	case "checkout.session.completed":
		if v["mode"] != "subscription" {
			return nil
		}
		e.subscription = text(v["subscription"])
		e.plan = text(object(v["metadata"])["provider_plan"])
		return e.claim(text(v["client_reference_id"]), text(v["id"]))
	case "customer.subscription.deleted":
		e.subscription = text(v["id"])
		e.start = epoch(v["created"])
		e.end = epoch(v["ended_at"])
		e.kind = "cancelled"
	case "refund.created", "refund.updated":
		if v["status"] != "succeeded" {
			return nil
		}
		if v["currency"] != "usd" || text(v["id"]) == "" {
			return errEvidence
		}
		e.kind = "refunded"
		e.event = "refund:" + text(v["id"])
		e.start = epoch(v["created"])
		e.end = e.start.Add(time.Second)
		e.charge = text(v["payment_intent"])
		e.amount = int64Number(v["amount"])
	case "invoice.payment_succeeded", "invoice.payment_failed":
		e.subscription = invoiceSub(v)
		if e.subscription == "" {
			return nil
		}
		lines := object(v["lines"])
		items, _ := lines["data"].([]any)
		if len(items) != 1 || lines["has_more"] == true || v["currency"] != "usd" {
			return errEvidence
		}
		line := object(items[0])
		period := object(line["period"])
		e.start = epoch(period["start"])
		e.end = epoch(period["end"])
		if kind == "invoice.payment_failed" {
			e.kind = "failed"
			e.charge = text(v["id"])
		} else {
			if v["status"] != "paid" || v["amount_remaining"] != float64(0) || v["paid_out_of_band"] == true {
				return errEvidence
			}
			e.kind = "paid"
			e.amount = int64Number(v["amount_paid"])
			e.charge = invoicePaymentID(v)
			if e.charge == "" && v["payments"] == nil {
				e.charge = e.expandedPayment(text(v["id"]))
			}
			e.plan = text(object(line["price"])["id"])
			if e.plan == "" {
				e.plan = text(object(object(line["pricing"])["price_details"])["price"])
			}
		}
	default:
		return nil
	}
	return e.record()
}

func int64Number(value any) int64 {
	n, _ := value.(float64)
	if n <= 0 || n > 99999999 || float64(int64(n)) != n {
		return 0
	}
	return int64(n)
}

func (e softwareEvidence) paypalEvent(kind string, v map[string]any, created string) error {
	e.start, _ = time.Parse(time.RFC3339, created)
	e.end = e.start.Add(time.Second)
	e.subscription = text(v["id"])
	e.customer = text(object(v["subscriber"])["payer_id"])
	e.plan = text(v["plan_id"])
	switch kind {
	case "BILLING.SUBSCRIPTION.ACTIVATED":
		sub, err := e.activePayPalSubscription()
		if err != nil || sub["custom_id"] != v["custom_id"] || sub["plan_id"] != e.plan || object(sub["subscriber"])["payer_id"] != e.customer {
			return errEvidence
		}
		return e.claim(text(v["custom_id"]), e.subscription)
	case "BILLING.SUBSCRIPTION.CANCELLED", "BILLING.SUBSCRIPTION.EXPIRED":
		e.kind = "cancelled"
		e.end = e.start
	case "BILLING.SUBSCRIPTION.PAYMENT.FAILED":
		e.kind = "failed"
		e.charge = e.event
	case "PAYMENT.SALE.REFUNDED", "PAYMENT.SALE.COMPLETED":
		amount := object(v["amount"])
		minor, currency, err := paypalAmount(map[string]any{"amount": map[string]any{"currency_code": amount["currency"], "value": amount["total"]}})
		if err != nil || currency != "USD" || minor <= 0 || minor > 99999999 || text(v["id"]) == "" {
			return errEvidence
		}
		e.amount = minor
		if kind == "PAYMENT.SALE.REFUNDED" {
			e.kind = "refunded"
			e.charge = text(v["sale_id"])
			e.subscription = ""
			e.event = "refund:" + text(v["id"])
			e.start, _ = time.Parse(time.RFC3339, text(v["create_time"]))
			e.end = e.start.Add(time.Second)
			break
		}
		e.kind = "paid"
		e.charge = text(v["id"])
		e.subscription = text(v["billing_agreement_id"])
		if !strings.HasPrefix(e.subscription, "I-") || !strings.EqualFold(text(v["state"]), "completed") {
			return errEvidence
		}
		sub, err := e.activePayPalSubscription()
		if err != nil {
			return err
		}
		e.plan = text(sub["plan_id"])
		e.customer = text(object(sub["subscriber"])["payer_id"])
		info := object(sub["billing_info"])
		last := object(info["last_payment"])
		value, unit, err := paypalAmount(last)
		if err != nil || value != minor || unit != "USD" {
			return errEvidence
		}
		e.start, _ = time.Parse(time.RFC3339, text(last["time"]))
		saleTime, err := time.Parse(time.RFC3339, text(v["create_time"]))
		if err != nil || saleTime.Sub(e.start).Abs() > 5*time.Minute {
			return errEvidence
		}
		e.end, _ = time.Parse(time.RFC3339, text(info["next_billing_time"]))
	default:
		return nil
	}
	return e.record()
}
