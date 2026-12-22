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

func TestPayPalCaptureResult(t *testing.T) {
	capture := map[string]any{"id": "CAP-1"}
	payments := map[string]any{"captures": []any{capture}}
	unit := map[string]any{"payments": payments}
	order := map[string]any{"id": "ORDER-1", "purchase_units": []any{unit}}
	for state, want := range map[string]string{"COMPLETED": "succeeded", "PENDING": "processing", "DECLINED": "failed", "FAILED": "failed", "": "", "UNKNOWN": ""} {
		capture["status"] = state
		_, event := paypalCaptureResult("ORDER-1", order)
		if paypalEventStatus(event) != want {
			t.Errorf("%s mapped to %s", state, event)
		}
	}
	capture["status"] = "COMPLETED"
	reject := func(id string) {
		t.Helper()
		if _, event := paypalCaptureResult(id, order); event != "" {
			t.Errorf("unexpected event %s", event)
		}
	}
	reject("OTHER")
	payments["captures"] = []any{capture, capture}
	reject("ORDER-1")
	payments["captures"] = []any{capture}
	delete(capture, "id")
	reject("ORDER-1")
	delete(order, "purchase_units")
	reject("ORDER-1")
}

func TestPayPalApprovalThenSettlement(t *testing.T) {
	oldURL, oldID, oldSecret, oldHook, oldRW, oldJWT := paypalURL, paypalClientID, paypalSecret, paypalWebhook, rwURL, jwtSecret
	defer func() {
		paypalURL, paypalClientID, paypalSecret, paypalWebhook, rwURL, jwtSecret = oldURL, oldID, oldSecret, oldHook, oldRW, oldJWT
	}()
	writes := make(chan string, 4)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/oauth2/token":
			w.Write([]byte(`{"access_token":"token"}`))
		case "/v1/notifications/verify-webhook-signature":
			w.Write([]byte(`{"verification_status":"SUCCESS"}`))
		case "/v2/checkout/orders/O1/capture":
			if r.Header.Get("PayPal-Request-Id") != "E1:capture" {
				t.Error("missing stable capture request ID")
			}
			w.Write([]byte(`{"id":"O1","purchase_units":[{"payments":{"captures":[{"id":"C1","status":"PENDING","amount":{"value":"25.00","currency_code":"USD"}}]}}]}`))
		case "/rpc/payment_apply_provider_webhook":
			var body map[string]any
			if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
				t.Error(err)
			}
			if body["p_provider_id"] != "O1" || body["p_amount_minor"] != float64(2500) || body["p_currency"] != "USD" || body["p_signature_verified"] != true {
				t.Error("incorrect payment evidence")
			}
			writes <- text(body["p_status"])
			w.Write([]byte("{}"))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	paypalURL, paypalClientID, paypalSecret, paypalWebhook, rwURL, jwtSecret = server.URL, "client", "secret", "hook", server.URL, "01234567890123456789012345678901"
	for _, step := range []struct{ body, want string }{
		{`{"id":"E1","event_type":"CHECKOUT.ORDER.APPROVED","resource":{"id":"O1","purchase_units":[{}]}}`, "processing"},
		{`{"id":"E2","event_type":"PAYMENT.CAPTURE.COMPLETED","resource":{"id":"C1","amount":{"value":"25.00","currency_code":"USD"},"supplementary_data":{"related_ids":{"order_id":"O1"}}}}`, "succeeded"},
	} {
		res := paypalWebhookHandler(&registryHTTPEvent{request: httptest.NewRequest("POST", "/v1/webhooks/paypal", nil), body: []byte(step.body)})
		if res.StatusCode != 200 || len(writes) != 1 || <-writes != step.want {
			t.Fatalf("expected %s, HTTP %d", step.want, res.StatusCode)
		}
	}
}
