package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestPayPalHostedSoftwareFeeOrder(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/oauth2/token":
			user, pass, ok := r.BasicAuth()
			if !ok || user != "client" || pass != "secret" {
				t.Errorf("missing PayPal basic authentication")
			}
			_, _ = w.Write([]byte(`{"access_token":"token"}`))
		case "/v2/checkout/orders":
			if r.Header.Get("Authorization") != "Bearer token" || r.Header.Get("PayPal-Request-Id") != "idem-1" {
				t.Errorf("missing PayPal authorization or idempotency header")
			}
			var body map[string]any
			if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
				t.Fatal(err)
			}
			unit := object(body["purchase_units"].([]any)[0])
			amount := object(unit["amount"])
			if amount["currency_code"] != "USD" || amount["value"] != "25.00" || unit["custom_id"] != "payment-1" {
				t.Errorf("unsafe PayPal amount or reference: %#v", unit)
			}
			if _, exists := body["card"]; exists {
				t.Fatal("raw card input must never be sent")
			}
			_, _ = w.Write([]byte(`{"id":"ORDER-1","status":"CREATED","links":[{"rel":"payer-action","href":"https://www.sandbox.paypal.com/checkoutnow?token=ORDER-1"}]}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	oldURL, oldID, oldSecret := paypalURL, paypalClientID, paypalSecret
	paypalURL, paypalClientID, paypalSecret = server.URL, "client", "secret"
	defer func() { paypalURL, paypalClientID, paypalSecret = oldURL, oldID, oldSecret }()

	order, err := startPayPalOrder("payment-1", createInput{BusinessReference: "software-fee:invoice-1", AmountMinor: 2500, Currency: "USD", Connector: "paypal"}, identity{Subject: "re8ch:user:1"}, "re8ch", "idem-1")
	if err != nil || text(order["id"]) != "ORDER-1" {
		t.Fatalf("PayPal order = %#v, %v", order, err)
	}
	if got := paypalApprovalURL(order); got != "https://www.sandbox.paypal.com/checkoutnow?token=ORDER-1" || !validPayPalApprovalURL(got) {
		t.Fatalf("approval URL = %q", got)
	}
}

func TestPayPalCheckoutURLRejectsLookalikes(t *testing.T) {
	for _, candidate := range []string{
		"http://www.paypal.com/checkout", "https://paypal.example/checkout",
		"https://www.paypal.com.evil.example/checkout", "https://www.paypal.com/checkout#fragment",
	} {
		if validPayPalApprovalURL(candidate) {
			t.Fatalf("unsafe PayPal checkout URL accepted: %s", candidate)
		}
	}
}

func TestApprovedServiceFeeTiers(t *testing.T) {
	for _, amount := range []int64{2500, 5000, 10000, 25500} {
		if !approvedServiceFee(amount, "usd") {
			t.Fatalf("approved USD service fee rejected: %d", amount)
		}
	}
	for _, amount := range []int64{1, 2499, 2501, 20000, 25600} {
		if approvedServiceFee(amount, "USD") {
			t.Fatalf("unapproved USD service fee accepted: %d", amount)
		}
	}
	if approvedServiceFee(2500, "CNY") {
		t.Fatal("non-USD service fee accepted")
	}
}

func TestPayPalWebhookNormalization(t *testing.T) {
	resource := map[string]any{
		"id": "CAPTURE-1", "amount": map[string]any{"currency_code": "usd", "value": "255.00"},
		"supplementary_data": map[string]any{"related_ids": map[string]any{"order_id": "ORDER-1"}},
	}
	minor, currency, err := paypalAmount(resource)
	if err != nil || minor != 25500 || currency != "USD" || paypalOrderID(resource) != "ORDER-1" {
		t.Fatalf("normalized PayPal resource = %d %q %q %v", minor, currency, paypalOrderID(resource), err)
	}
	if paypalEventStatus("PAYMENT.CAPTURE.COMPLETED") != "succeeded" || paypalEventStatus("PAYMENT.CAPTURE.REFUNDED") != "refunded" {
		t.Fatal("PayPal terminal event mapping changed")
	}
	if _, _, err := paypalAmount(map[string]any{"amount": map[string]any{"currency_code": "USD", "value": "255.001"}}); err == nil {
		t.Fatal("sub-cent PayPal amount accepted")
	}
}
