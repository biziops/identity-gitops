package main

import (
	"net/http"
	"regexp"
	"strings"
)

var usagePayPalID = regexp.MustCompile(`^[A-Z0-9]{1,32}$`)
var usagePayPalAmount = regexp.MustCompile(`^[0-9]{1,6}(\.[0-9]{1,2})?$`)

func (e softwareEvidence) usageRPC(name, id string, fields map[string]any) (map[string]any, error) {
	fields["p_provider"] = e.merchant.Provider
	fields["p_merchant"] = e.merchant.ID
	fields["p_provider_id"] = id
	return rpcWithRole(rwURL, jwtSecret, "software_event_writer", "payment", name, fields)
}

func (e softwareEvidence) usageOrder(id string) (map[string]any, error) {
	order, err := e.usageRPC("siren_usage_order", id, map[string]any{})
	amount := int64Number(order["amount_minor"])
	if err != nil || order["provider"] != e.merchant.Provider || order["merchant"] != e.merchant.ID || !softwareID.MatchString(text(order["obligation"])) || text(order["provider_customer"]) == "" || order["currency"] != "USD" || amount == 0 || amount > 2000 {
		return nil, errEvidence
	}
	return order, nil
}

func (e softwareEvidence) recordUsage(id string) error {
	if e.amount <= 0 || e.charge == "" || e.event == "" {
		return errEvidence
	}
	return acceptedEvidence(e.usageRPC("siren_usage_event", id, map[string]any{
		"p_charge": e.charge, "p_event": e.event, "p_kind": e.kind, "p_customer": e.customer, "p_amount_minor": e.amount, "p_currency": "USD",
	}))
}

// Called only after the destination signature and live merchant have been verified.
func (e softwareEvidence) usageEvent(kind string, v map[string]any) error {
	if e.merchant.Sandbox || e.merchant.ID == "" || e.event == "" {
		return errEvidence
	}
	if e.merchant.Provider == "paypal" {
		return e.paypalUsageEvent(kind, v)
	}
	if e.merchant.Provider != "stripe" {
		return errEvidence
	}
	switch kind {
	case "checkout.session.completed", "checkout.session.async_payment_succeeded":
		ref := text(object(v["metadata"])["usage_obligation"])
		if v["mode"] != "payment" || ref == "" {
			return nil
		}
		if kind == "checkout.session.completed" && v["payment_status"] == "unpaid" {
			return nil
		}
		id := text(v["id"])
		e.charge = text(v["payment_intent"])
		e.customer = text(v["customer"])
		e.amount = int64Number(v["amount_total"])
		if !strings.HasPrefix(id, "cs_live_") || !strings.HasPrefix(e.charge, "pi_") || !softwareID.MatchString(ref) || v["client_reference_id"] != ref || v["payment_status"] != "paid" || v["currency"] != "usd" {
			return errEvidence
		}
		order, err := e.usageOrder(id)
		if err != nil || order["obligation"] != ref || order["provider_customer"] != e.customer || int64Number(order["amount_minor"]) != e.amount {
			return errEvidence
		}
		e.kind = "paid"
		e.event = "payment:" + e.charge
		return e.recordUsage(id)
	case "refund.created", "refund.updated":
		if v["status"] != "succeeded" {
			return nil
		}
		e.charge = text(v["payment_intent"])
		if v["currency"] != "usd" || !strings.HasPrefix(e.charge, "pi_") || text(v["id"]) == "" {
			return errEvidence
		}
		e.kind = "refunded"
		e.event = "refund:" + text(v["id"])
		e.amount = int64Number(v["amount"])
		return e.recordUsage("")
	default:
		return nil
	}
}

func usageAmount(v map[string]any) int64 {
	n, c, err := paypalAmount(v)
	if err != nil || c != "USD" || !usagePayPalAmount.MatchString(text(object(v["amount"])["value"])) {
		return 0
	}
	return n
}

func usageRefundCapture(v map[string]any) string {
	id := text(object(object(v["supplementary_data"])["related_ids"])["capture_id"])
	links, _ := v["links"].([]any)
	for _, l := range links {
		link := object(l)
		if link["rel"] != "up" {
			continue
		}
		// Extract an identifier only. Never follow webhook-supplied URLs.
		raw, ok := strings.CutPrefix(text(link["href"]), "https://api-m.paypal.com/v2/payments/captures/")
		if !ok || (id != "" && raw != id) {
			return ""
		}
		id = raw
	}
	return id
}

func (e softwareEvidence) paypalUsageEvent(kind string, v map[string]any) error {
	id := text(v["id"])
	switch kind {
	case "PAYMENT.CAPTURE.REFUNDED":
		if v["status"] != "COMPLETED" || !usagePayPalID.MatchString(id) {
			return errEvidence
		}
		e.charge = usageRefundCapture(v)
		if !usagePayPalID.MatchString(e.charge) {
			return errEvidence
		}
		e.event = "refund:" + id
		e.amount = usageAmount(v)
		e.kind = "refunded"
		return e.recordUsage("")
	case "PAYMENT.CAPTURE.COMPLETED":
		e.charge = id
		id = text(object(object(v["supplementary_data"])["related_ids"])["order_id"])
		if v["status"] != "COMPLETED" || !usagePayPalID.MatchString(e.charge) {
			return errEvidence
		}
	case "CHECKOUT.ORDER.APPROVED":
	default:
		return nil
	}
	if !usagePayPalID.MatchString(id) {
		return errEvidence
	}
	order, err := e.usageOrder(id)
	if err != nil {
		return err
	}
	e.customer = text(order["provider_customer"])
	e.amount = int64Number(order["amount_minor"])
	if e.charge != "" && usageAmount(v) != e.amount {
		return errEvidence
	}
	if order["order_paid"] == true {
		if !usagePayPalID.MatchString(text(order["paid_charge"])) || (e.charge != "" && order["paid_charge"] != e.charge) {
			return errEvidence
		}
		return nil
	}
	token, err := e.merchant.paypalMerchantToken()
	if err != nil {
		return err
	}
	path := "/v2/checkout/orders/" + id
	ref := text(order["obligation"])
	for attempt := 0; attempt < 2; attempt++ {
		current, err := paypalJSON(http.MethodGet, path, token, "", nil)
		units, _ := current["purchase_units"].([]any)
		if err != nil || current["id"] != id || current["intent"] != "CAPTURE" || object(current["payer"])["payer_id"] != e.customer || len(units) != 1 {
			return errEvidence
		}
		unit := object(units[0])
		if object(unit["payee"])["merchant_id"] != e.merchant.ID || unit["reference_id"] != ref || unit["custom_id"] != ref || unit["invoice_id"] != ref || usageAmount(unit) != e.amount {
			return errEvidence
		}
		captures, _ := object(unit["payments"])["captures"].([]any)
		if current["status"] == "APPROVED" && attempt == 0 && kind == "CHECKOUT.ORDER.APPROVED" && len(captures) == 0 {
			// A second delivery can race the first. Use the same capture key, then
			// read the authoritative order including the capture before recording.
			result, err := paypalJSON(http.MethodPost, path+"/capture", token, "capture-"+id, map[string]any{})
			if err != nil || result["id"] != id || result["status"] != "COMPLETED" {
				return errEvidence
			}
			continue
		}
		if current["status"] != "COMPLETED" || len(captures) != 1 {
			return errEvidence
		}
		capture := object(captures[0])
		charge := text(capture["id"])
		if !usagePayPalID.MatchString(charge) || (e.charge != "" && charge != e.charge) || capture["status"] != "COMPLETED" || usageAmount(capture) != e.amount {
			return errEvidence
		}
		e.charge = charge
		e.kind = "paid"
		e.event = "capture:" + charge
		return e.recordUsage(id)
	}
	return errEvidence
}
