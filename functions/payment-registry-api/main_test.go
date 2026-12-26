package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestAuthorizedTenant(t *testing.T) {
	id := identity{Subject: "re8ch:user:7", Groups: []string{"tenant:qwen:member", "tenant:tenant:billing"}}
	if got, err := authorizedTenant("qwen", id); err != nil || got != "qwen" {
		t.Fatalf("authorized tenant = %q, %v", got, err)
	}
	if _, err := authorizedTenant("other", id); err == nil {
		t.Fatal("expected unauthorized tenant to fail")
	}
	if _, err := authorizedTenant("", id); err == nil {
		t.Fatal("expected ambiguous tenant selection to fail")
	}
}

func TestAuthenticateGoTrueIdentity(t *testing.T) {
	const userID = "46c34c5f-3efe-4a04-8c26-67b0737da1c1"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v2/me" || r.Header.Get("Authorization") != "Bearer gotrue-token" {
			t.Errorf("unexpected identity request: %s", r.URL.Path)
		}
		_, _ = w.Write([]byte(`{"identity":{"subject":"` + userID + `","issuer":"gotrue","organizations":[{"tenantRef":"re8ch","role":"owner"}]}}`))
	}))
	defer server.Close()
	oldURL := authURL
	authURL = server.URL
	defer func() { authURL = oldURL }()
	id, err := authenticateHeaders("Bearer gotrue-token", "")
	if err != nil || id.Subject != "re8ch:user:"+userID {
		t.Fatalf("identity = %#v, error = %v", id, err)
	}
	if tenant, err := authorizedTenant("re8ch", id); err != nil || tenant != "re8ch" {
		t.Fatalf("tenant = %q, error = %v", tenant, err)
	}
}

func TestParseOfficialHyperSwitchWebhook(t *testing.T) {
	eventType, payment, status := parseHyperSwitchWebhook(map[string]any{
		"event_id": "evt_1", "event_type": "payment_succeeded",
		"content": map[string]any{"type": "payment_details", "object": map[string]any{
			"payment_id": "pay_1", "amount": float64(100), "currency": "CNY", "status": "succeeded",
		}},
	})
	if eventType != "payment_succeeded" || status != "succeeded" || payment["payment_id"] != "pay_1" {
		t.Fatalf("unexpected official webhook parse: %q %q %#v", eventType, status, payment)
	}
}

func TestAuthorizedTenantDefaultsSingleMembership(t *testing.T) {
	id := identity{Subject: "re8ch:user:8", Groups: []string{"tenant:qwen:owner", "service:image:user"}}
	if got, err := authorizedTenant("", id); err != nil || got != "qwen" {
		t.Fatalf("default tenant = %q, %v", got, err)
	}
}

func TestStripeHostedCheckoutRequest(t *testing.T) {
	oldProfile := hsProfileID
	hsProfileID = "pro_test"
	defer func() { hsProfileID = oldProfile }()
	request := hyperSwitchPaymentRequest("pay_test", createInput{BusinessReference: "order-1", AmountMinor: 125, Currency: "usd", Connector: "stripe"}, identity{Subject: "user-1"}, "tenant-1")
	if request["confirm"] != false || request["payment_link"] != true {
		t.Fatalf("Stripe must create an unconfirmed hosted payment: %#v", request)
	}
	if request["return_url"] != "https://auth.re8ch.com/#billing" {
		t.Fatalf("Stripe hosted payment needs an Auth Center return URL: %#v", request)
	}
	if request["profile_id"] != "pro_test" {
		t.Fatalf("Stripe hosted payment needs the configured merchant profile: %#v", request)
	}
	if _, ok := request["payment_method"]; ok {
		t.Fatal("Stripe request must not include raw card or wallet payment data")
	}
	if request["currency"] != "USD" {
		t.Fatal("currency was not normalized")
	}
	for _, candidate := range []string{"http://pay-api.service.re8ch.com/link", "https://evil.example/link", "https://pay-api.service.re8ch.com.evil.example/link", "https://pay-api.service.re8ch.com/link#fragment"} {
		if validCheckoutURL(candidate) {
			t.Fatalf("unsafe checkout URL accepted: %s", candidate)
		}
	}
	if !validCheckoutURL("https://pay-api.service.re8ch.com/payment_link/pl_123") {
		t.Fatal("public Hyperswitch checkout URL rejected")
	}
}

func TestChinaWalletMethodTypes(t *testing.T) {
	request := hyperSwitchPaymentRequest("pay_test", createInput{Connector: "wechatpay", AmountMinor: 100, Currency: "CNY"}, identity{}, "tenant-1")
	if request["confirm"] != true || request["payment_method"] != "wallet" || request["payment_method_type"] != "we_chat_pay" {
		t.Fatalf("wallet request changed: %#v", request)
	}
	ali := hyperSwitchPaymentRequest("pay_test", createInput{Connector: "alipay", AmountMinor: 100, Currency: "CNY"}, identity{}, "tenant-1")
	if ali["payment_method_type"] != "ali_pay" {
		t.Fatalf("Alipay method type mismatch: %#v", ali)
	}
	if _, ok := request["payment_link"]; ok {
		t.Fatal("wallet request unexpectedly requested hosted checkout")
	}
}

func TestStripeHostedCheckoutCallsHyperSwitch(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/payments" || r.Header.Get("Idempotency-Key") != "idem-1" {
			t.Errorf("unexpected Hyperswitch request: %s %s", r.Method, r.URL.Path)
		}
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Errorf("invalid request body: %v", err)
		}
		if body["payment_link"] != true || body["confirm"] != false {
			t.Errorf("not a hosted checkout request: %#v", body)
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"payment_id":"pay_test","status":"requires_payment_method","payment_link":{"link":"https://pay-api.service.re8ch.com/payment_link/pl_test"}}`))
	}))
	defer server.Close()
	oldURL, oldKey, oldProfile := hsURL, hsKey, hsProfileID
	hsURL, hsKey, hsProfileID = server.URL, "test-only-key", "pro_test"
	defer func() { hsURL, hsKey, hsProfileID = oldURL, oldKey, oldProfile }()
	out, err := startHyperSwitch("pay_test", createInput{Connector: "stripe", AmountMinor: 125, Currency: "USD"}, identity{}, "tenant-1", "idem-1")
	if err != nil || object(out["payment_link"])["link"] != "https://pay-api.service.re8ch.com/payment_link/pl_test" {
		t.Fatalf("hosted checkout response = %#v, %v", out, err)
	}
}
