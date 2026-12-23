package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestSirenUsageCheckout(t *testing.T) {
	client, auth, db, key, base, id, secret := httpClient, authURL, rwURL, jwtSecret, paypalURL, paypalClientID, paypalSecret
	defer func() {
		httpClient, authURL, rwURL, jwtSecret, paypalURL, paypalClientID, paypalSecret = client, auth, db, key, base, id, secret
	}()
	authURL, rwURL, jwtSecret = "https://auth.invalid", "https://db.invalid", "test-secret"
	paypalURL, paypalClientID, paypalSecret = "https://api-m.paypal.com", "id", "secret"
	configureSirenPayPal(t)
	t.Setenv("SOFTWARE_USAGE_CHECKOUT", "enabled")
	t.Setenv("SOFTWARE_USAGE_STRIPE_SIGNING_SECRET", "fixture")
	t.Setenv("SOFTWARE_USAGE_PAYPAL_WEBHOOK_ID", "usage")
	t.Setenv("SOFTWARE_STRIPE_ACCOUNT", "acct_A")
	t.Setenv("SOFTWARE_STRIPE_RESTRICTED_KEY", "rk_live_fixture")
	const buyer = "11111111-1111-4111-8111-111111111111"
	const ref = "22222222-2222-4222-8222-222222222222"
	for _, provider := range []string{"stripe", "paypal"} {
		customer := "cus_A"
		if provider == "paypal" {
			customer = "BBBBBBBBBBBBB"
		}
		row := map[string]any{"obligation": ref, "payer": "re8ch:user:" + buyer, "tenant": "org", "currency": "USD", "provider": provider, "merchant": liveMerchant(provider).ID, "provider_customer": customer, "amount_minor": 101, "signed_contract": "signed", "revision": sirenMonthly, "period_start": "2026-11-01", "evidence_sha256": strings.Repeat("a", 64), "checkout_expires": time.Now().Add(time.Hour).Unix()}
		calls := 0
		httpClient = &http.Client{Transport: checkoutTransport(func(r *http.Request) (*http.Response, error) {
			out := ""
			switch r.URL.Path {
			case "/v2/me":
				out = `{"identity":{"subject":"` + buyer + `","organizations":[{"tenantRef":"org","role":"member"}]}}`
			case "/rpc/siren_usage_checkout":
				raw, _ := json.Marshal(row)
				out = string(raw)
			case "/v1/checkout/sessions":
				calls++
				if r.FormValue("line_items[0][quantity]") != "101" || r.FormValue("customer") != customer || r.FormValue("metadata[usage_obligation]") != ref || r.Header.Get("Idempotency-Key") != ref {
					t.Fatal("invalid Stripe order")
				}
				out = `{"id":"cs_live_test","url":"https://checkout.stripe.com/c/pay/cs_live_test#fragment","livemode":true,"client_reference_id":"` + ref + `"}`
			case "/v1/oauth2/token":
				out = `{"access_token":"fixture","app_id":"APP-A"}`
			case "/v2/checkout/orders":
				calls++
				var order map[string]any
				if json.NewDecoder(r.Body).Decode(&order) != nil || r.Header.Get("PayPal-Request-Id") != ref {
					t.Fatal("invalid order")
				}
				u := object(order["purchase_units"].([]any)[0])
				if u["invoice_id"] != ref || object(u["amount"])["value"] != "1.01" || object(u["payee"])["merchant_id"] != row["merchant"] {
					t.Fatal("wrong PayPal terms")
				}
				out = `{"id":"ORDER123","links":[{"rel":"payer-action","href":"https://www.paypal.com/checkoutnow?token=ORDER123"}]}`
			case "/rpc/siren_usage_save":
				var args map[string]string
				if json.NewDecoder(r.Body).Decode(&args) != nil || args["p_obligation"] != ref {
					t.Fatal("missing reference")
				}
				row["provider_id"], row["approval_url"] = args["p_provider_id"], args["p_approval_url"]
				out = `{"saved":true}`
			default:
				t.Fatal(r.URL)
			}
			return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(out))}, nil
		})}
		run := func(want int) {
			t.Helper()
			r := httptest.NewRequest("POST", "/payment/v1/software-usage-checkouts", strings.NewReader(`{"obligation_id":"`+ref+`"}`))
			r.Header.Set("Authorization", "Bearer customer")
			r.Header.Set("X-RE8CH-Tenant", "org")
			w := httptest.NewRecorder()
			registryHTTPHandler(w, r)
			if w.Code != want {
				t.Fatalf("%s %d: %s", provider, w.Code, w.Body)
			}
		}
		run(200)
		run(200)
		row["amount_minor"] = 2001
		run(404)
		row["amount_minor"] = 101
		row["tenant"] = "other"
		run(404)
		if calls != 1 {
			t.Fatal("duplicate checkout")
		}
	}
}
