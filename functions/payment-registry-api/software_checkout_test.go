package main

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"
)

type fixtureReservations struct {
	bill     softwareBill
	saved    checkoutApproval
	failSave bool
}

func (f *fixtureReservations) Reserve(_, _, _ string) (softwareBill, checkoutApproval, error) {
	return f.bill, f.saved, nil
}
func (f *fixtureReservations) SaveApproval(b softwareBill, a checkoutApproval) error {
	if f.failSave || b != f.bill {
		return errors.New("write conflict")
	}
	f.saved = a
	return nil
}

type checkoutTransport func(*http.Request) (*http.Response, error)

func (f checkoutTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func checkoutFixture(provider, mode string) softwareBill {
	b := softwareBill{Tenant: "tenant-A", Payer: "user-A", Merchant: "merchant-A", ID: "invoice-A", Revision: "v1", Provider: provider, Mode: mode, AmountUSDMinor: 1234}
	if mode == "usage" {
		b.Period = "2026-11"
		b.Closeout = "closed-statement-A"
	}
	if mode == "subscription" {
		b.AmountUSDMinor = 0
		b.Plan = "price_abc"
		if provider == "paypal" {
			b.Plan = "P-ABC"
		}
	}
	return b
}
func TestSoftwareHostedCheckouts(t *testing.T) {
	oldClient, oldURL, oldID, oldSecret := httpClient, paypalURL, paypalClientID, paypalSecret
	defer func() { httpClient, paypalURL, paypalClientID, paypalSecret = oldClient, oldURL, oldID, oldSecret }()
	paypalURL, paypalClientID, paypalSecret = "https://api-m.sandbox.paypal.com", "fixture", "fixture"
	for _, provider := range []string{"stripe", "paypal"} {
		for _, mode := range []string{"one_off", "milestone", "usage", "subscription"} {
			t.Run(provider+"/"+mode, func(t *testing.T) {
				b := checkoutFixture(provider, mode)
				store := &fixtureReservations{bill: b, failSave: true}
				m := softwareMerchant{ID: b.Merchant, Provider: provider, Sandbox: true, StripeKey: "rk_test_fixture"}
				ref := b.reference()
				calls := 0
				httpClient = &http.Client{Transport: checkoutTransport(func(r *http.Request) (*http.Response, error) {
					if r.Method != "POST" {
						t.Fatal("unexpected method")
					}
					raw, _ := io.ReadAll(r.Body)
					for _, private := range []string{b.Tenant, b.Payer, b.ID, "closed-statement-A"} {
						if strings.Contains(string(raw), private) {
							t.Fatal("private identifier sent")
						}
					}
					var response string
					switch r.URL.Path {
					case "/v1/oauth2/token":
						if r.URL.Host != "api-m.sandbox.paypal.com" {
							t.Fatal("wrong auth host")
						}
						response = `{"access_token":"mock"}`
					case "/v1/checkout/sessions":
						calls++
						if provider != "stripe" || r.URL.Host != "api.stripe.com" || r.Header.Get("Idempotency-Key") != ref || r.Header.Get("Authorization") != "Bearer rk_test_fixture" {
							t.Fatal("incorrect Stripe binding")
						}
						r.Body = io.NopCloser(strings.NewReader(string(raw)))
						if err := r.ParseForm(); err != nil {
							t.Fatal(err)
						}
						f := r.Form.Get
						if f("client_reference_id") != ref {
							t.Fatal("missing reference")
						}
						if mode == "subscription" {
							if f("mode") != "subscription" || f("line_items[0][price]") != b.Plan || f("subscription_data[metadata][obligation]") != ref {
								t.Fatal("bad subscription")
							}
						} else if f("mode") != "payment" || f("line_items[0][price_data][unit_amount]") != "1234" || f("payment_intent_data[metadata][obligation]") != ref {
							t.Fatal("bad amount or metadata")
						}
						response = `{"id":"cs_test_123","url":"https://checkout.stripe.com/c/pay/cs_test_123#checkout","livemode":false,"client_reference_id":"` + ref + `"}`
					case "/v1/billing/subscriptions", "/v2/checkout/orders":
						calls++
						if provider != "paypal" || r.URL.Host != "api-m.sandbox.paypal.com" || r.Header.Get("PayPal-Request-Id") != ref || r.Header.Get("Authorization") != "Bearer mock" {
							t.Fatal("incorrect PayPal binding")
						}
						var v map[string]any
						if err := json.Unmarshal(raw, &v); err != nil {
							t.Fatal(err)
						}
						if mode == "subscription" {
							if r.URL.Path != "/v1/billing/subscriptions" || v["plan_id"] != b.Plan || v["custom_id"] != ref {
								t.Fatal("bad PayPal plan")
							}
							response = `{"id":"I-123","links":[{"rel":"approve","href":"https://www.sandbox.paypal.com/webapps/billing/subscriptions?ba_token=BA-ABC"}]}`
						} else {
							u := object(v["purchase_units"].([]any)[0])
							if r.URL.Path != "/v2/checkout/orders" || u["custom_id"] != ref || object(u["amount"])["value"] != "12.34" {
								t.Fatal("bad PayPal order")
							}
							response = `{"id":"ORDER","links":[{"rel":"payer-action","href":"https://www.sandbox.paypal.com/checkoutnow?token=ORDER"}]}`
						}
					default:
						t.Fatal("unexpected request")
					}
					return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(response))}, nil
				})}
				run := func() (checkoutApproval, error) { return m.checkout(store, b.Tenant, b.Payer, b.ID) }
				if a, err := run(); err == nil || a != (checkoutApproval{}) {
					t.Fatal("returned unsaved approval")
				}
				store.failSave = false
				a, err := run()
				if err != nil || a.URL == "" {
					t.Fatal(err)
				}
				if again, err := run(); err != nil || again != a || calls != 2 {
					t.Fatal("saved checkout not replayed")
				}
			})
		}
	}
}
func TestSoftwareBillIsolation(t *testing.T) {
	b := checkoutFixture("stripe", "usage")
	m := softwareMerchant{ID: b.Merchant, Provider: b.Provider, Sandbox: true}
	for _, change := range []func(*softwareBill){
		func(v *softwareBill) { v.Tenant = "other" }, func(v *softwareBill) { v.Payer = "other" }, func(v *softwareBill) { v.Merchant = "other" }, func(v *softwareBill) { v.ID = "other" }, func(v *softwareBill) { v.Provider = "paypal" }, func(v *softwareBill) { v.Closeout = "" }, func(v *softwareBill) { v.Period = "" }, func(v *softwareBill) { v.AmountUSDMinor = 0 }, func(v *softwareBill) { v.Mode = "subscription" }, func(v *softwareBill) { v.Plan = "price_bad" }, func(v *softwareBill) { v.Mode = "credits" },
	} {
		x := b
		change(&x)
		if _, err := m.checkout(&fixtureReservations{bill: x}, b.Tenant, b.Payer, b.ID); !errors.Is(err, invalidBill) {
			t.Fatalf("accepted mismatched bill: %v", err)
		}
	}
	for _, raw := range []string{"https://checkout.stripe.com.evil.example/c/pay/cs_test_123", "https://checkout.stripe.com/c/pay/cs_test_other", "https://checkout.stripe.com@invalid.example/c/pay/cs_test_123"} {
		if m.valid(checkoutApproval{"cs_test_123", raw}, b.Mode) {
			t.Fatal("unexpected approval URL")
		}
	}
}
