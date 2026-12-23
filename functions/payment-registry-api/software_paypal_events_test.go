package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
)

func TestSoftwarePayPalSaleWebhook(t *testing.T) {
	client, base, id, secret, db, key := httpClient, paypalURL, paypalClientID, paypalSecret, rwURL, jwtSecret
	defer func() {
		httpClient, paypalURL, paypalClientID, paypalSecret, rwURL, jwtSecret = client, base, id, secret, db, key
	}()
	paypalURL, paypalClientID, paypalSecret, rwURL, jwtSecret = "https://api-m.paypal.com", "fixture", "fixture", "https://db.invalid", strings.Repeat("x", 48)
	configureSirenPayPal(t)
	const sale = `{"id":"WH-1","event_type":"PAYMENT.SALE.COMPLETED","create_time":"2026-01-01T00:00:01Z","resource":{"id":"SALE-1","billing_agreement_id":"I-1","state":"completed","amount":{"currency":"USD","total":"9.00"},"create_time":"2026-01-01T00:00:00Z"}}`
	const subscription = `{"id":"I-1","custom_id":"12345678-1234-1234-1234-123456789abc","status":"ACTIVE","plan_id":"P-1","subscriber":{"payer_id":"BBBBBBBBBBBBB"},"billing_info":{"last_payment":{"time":"2026-01-01T00:00:00Z","amount":{"currency_code":"USD","value":"9.00"}},"next_billing_time":"2026-02-01T00:00:00Z"}}`
	const binding = `{"subscription":"I-1","customer":"BBBBBBBBBBBBB","provider_plan":"P-1","amount_minor":900,"currency":"USD","period_months":1}`
	for _, tc := range []struct {
		name         string
		code, writes int
	}{
		{"activation", 200, 2}, {"wrong subscriber", 503, 0}, {"sale and replay", 200, 2}, {"invalid signature", 401, 0}, {"pending", 503, 0}, {"wrong currency", 503, 0}, {"inactive", 503, 0}, {"stale sale", 503, 0}, {"wrong customer", 503, 0}, {"wrong plan", 503, 0}, {"wrong amount", 503, 0}, {"unclaimed", 503, 0}, {"ledger rejection", 503, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			payload, sub, bound := sale, subscription, binding
			switch tc.name {
			case "activation", "wrong subscriber":
				payload = `{"id":"WH-1","event_type":"BILLING.SUBSCRIPTION.ACTIVATED","create_time":"2026-01-01T00:00:01Z","resource":` + subscription + "}"
				if tc.name == "wrong subscriber" {
					sub = strings.Replace(sub, "BBBBBBBBBBBBB", "CCCCCCCCCCCCC", 1)
				}
			case "pending":
				payload = strings.Replace(payload, "completed", "pending", 1)
			case "wrong currency":
				payload = strings.Replace(payload, "USD", "EUR", 1)
			case "inactive":
				sub = strings.Replace(sub, "ACTIVE", "SUSPENDED", 1)
			case "stale sale":
				payload = strings.Replace(payload, "2026-01-01T00:00:00Z", "2025-12-01T00:00:00Z", 1)
			case "wrong customer":
				bound = strings.Replace(bound, "BBBBBBBBBBBBB", "other", 1)
			case "wrong plan":
				bound = strings.Replace(bound, "P-1", "P-2", 1)
			case "wrong amount":
				bound = strings.Replace(bound, "900", "901", 1)
			case "unclaimed":
				bound = "{}"
			}
			verified, writes := 0, 0
			var first map[string]any
			httpClient = &http.Client{Transport: checkoutTransport(func(r *http.Request) (*http.Response, error) {
				var body map[string]any
				if r.Method == "POST" && r.URL.Path != "/v1/oauth2/token" {
					if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
						t.Fatal(err)
					}
				}
				if strings.HasPrefix(r.URL.Path, "/rpc/") {
					if r.URL.Host != "db.invalid" || body["p_merchant"] != "AAAAAAAAAAAAA" || body["p_provider"] != "paypal" || body["p_subscription"] != "I-1" {
						t.Fatalf("invalid scope %v", body)
					}
				} else if r.URL.Host != "api-m.paypal.com" {
					t.Fatal(r.URL.Host)
				}
				var out string
				switch r.Method + " " + r.URL.Path {
				case "POST /v1/oauth2/token":
					out = `{"app_id":"APP-A","access_token":"mock"}`
				case "POST /v1/notifications/verify-webhook-signature":
					if body["webhook_id"] != "software-hook" || body["transmission_sig"] != "sig" || object(body["webhook_event"])["id"] != "WH-1" {
						t.Fatal("invalid verification request")
					}
					verified++
					out = `{"verification_status":"SUCCESS"}`
					if tc.name == "invalid signature" {
						out = `{"verification_status":"FAILURE"}`
					}
				case "GET /v1/billing/plans/P-1":
					out = planFixture
				case "GET /v1/billing/subscriptions/I-1":
					if verified == 0 || tc.code == 401 || r.Header.Get("Authorization") != "Bearer mock" {
						t.Fatal("unexpected subscription request")
					}
					out = sub
				case "POST /rpc/software_access_claim":
					if body["p_customer"] != "BBBBBBBBBBBBB" || body["p_provider_plan"] != "P-1" || body["p_reference"] != "12345678-1234-1234-1234-123456789abc" || body["p_checkout"] != "I-1" {
						t.Fatal(body)
					}
					writes++
					out = `{"result":"accepted"}`
					if writes > 1 {
						out = `{"result":"replay"}`
					}
				case "POST /rpc/software_access_binding":
					if body["p_charge"] != "SALE-1" {
						t.Fatal(body)
					}
					out = bound
				case "POST /rpc/software_access_event":
					writes++
					if body["p_kind"] != "paid" || body["p_charge"] != "SALE-1" || body["p_event"] != "WH-1" || body["p_currency"] != "USD" || body["p_amount_minor"] != float64(900) || body["p_start"] != "2026-01-01T00:00:00Z" || body["p_end"] != "2026-02-01T00:00:00Z" {
						t.Fatal(body)
					}
					out = `{"result":"accepted"}`
					if writes == 1 {
						first = body
					} else {
						if !reflect.DeepEqual(body, first) {
							t.Fatal("changed replay")
						}
						out = `{"result":"replay"}`
					}
					if tc.name == "ledger rejection" {
						out = `{"result":"rejected"}`
					}
				default:
					t.Fatal(r.Method, r.URL.Path)
				}
				return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(out))}, nil
			})}
			attempts := 1
			if tc.code == 200 {
				attempts = 2
			}
			for i := 0; i < attempts; i++ {
				req := httptest.NewRequest("POST", "/payment/v1/webhooks/software/paypal", strings.NewReader(payload))
				req.Header.Set("PayPal-Transmission-Sig", "sig")
				w := httptest.NewRecorder()
				registryHTTPHandler(w, req)
				if w.Code != tc.code {
					t.Fatalf("%d %s", w.Code, w.Body.String())
				}
			}
			if verified != attempts || writes != tc.writes {
				t.Fatalf("verified=%d writes=%d", verified, writes)
			}
		})
	}
}
