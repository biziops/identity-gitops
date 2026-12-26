package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	stripehook "github.com/stripe/stripe-go/v84/webhook"
)

func TestSoftwareUsageSettlement(t *testing.T) {
	client, db, key, base, id, secret := httpClient, rwURL, jwtSecret, paypalURL, paypalClientID, paypalSecret
	defer func() {
		httpClient, rwURL, jwtSecret, paypalURL, paypalClientID, paypalSecret = client, db, key, base, id, secret
	}()
	rwURL, jwtSecret = "https://db.invalid", "payment-test-key"
	paypalURL, paypalClientID, paypalSecret = "https://api-m.paypal.com", "fixture", "fixture"
	const merchant = "ABCDEFGHJKLMN"
	const ref = "11111111-1111-4111-8111-111111111111"
	t.Setenv("SOFTWARE_PAYPAL_CLIENT_ID", "software-id")
	t.Setenv("SOFTWARE_PAYPAL_CLIENT_SECRET", "software-secret")
	t.Setenv("SOFTWARE_PAYPAL_APP_ID", "app")
	t.Setenv("SOFTWARE_PAYPAL_MERCHANT", merchant)
	t.Setenv("SOFTWARE_STRIPE_ACCOUNT", merchant)
	t.Setenv("SOFTWARE_USAGE_STRIPE_SIGNING_SECRET", "usage-secret")
	t.Setenv("SOFTWARE_USAGE_PAYPAL_WEBHOOK_ID", "usage-hook")
	const money = `"amount":{"currency_code":"USD","value":"1.01"}`
	const paypalOrder = `{"id":"ORDER1","intent":"CAPTURE","status":"APPROVED","payer":{"payer_id":"buyer"},"purchase_units":[{"reference_id":"` + ref + `","custom_id":"` + ref + `","invoice_id":"` + ref + `","payee":{"merchant_id":"` + merchant + `"},` + money + `}]} `
	const capture = `"payments":{"captures":[{"id":"CAP1","status":"COMPLETED",` + money + `}]}`
	const stripe = `{"mode":"payment","id":"cs_live_1","payment_status":"paid","currency":"usd","amount_total":101,"customer":"buyer","payment_intent":"pi_1","client_reference_id":"` + ref + `","metadata":{"usage_obligation":"` + ref + `"}}`
	const completed = `{"id":"CAP1","status":"COMPLETED",` + money + `,"supplementary_data":{"related_ids":{"order_id":"ORDER1"}}}`
	const approved = `{"id":"ORDER1"}`
	for _, tc := range []struct {
		name, kind, resource string
		fail                 bool
		captures, writes     int
	}{
		{"stripe", "checkout.session.completed", stripe, false, 0, 1},
		{"async replay", "checkout.session.async_payment_succeeded", stripe, false, 0, 1},
		{"wrong customer", "checkout.session.completed", strings.Replace(stripe, "buyer", "other", 1), true, 0, 0},
		{"wrong total", "checkout.session.completed", strings.Replace(stripe, "101,", "102,", 1), true, 0, 0},
		{"deferred", "checkout.session.completed", strings.Replace(stripe, `"paid"`, `"unpaid"`, 1), false, 0, 0},
		{"stripe refund", "refund.updated", `{"status":"succeeded","id":"re_1","payment_intent":"pi_1","currency":"usd","amount":101}`, false, 0, 1},
		{"capture", "CHECKOUT.ORDER.APPROVED", approved, false, 1, 1},
		{"replay", "CHECKOUT.ORDER.APPROVED", approved, false, 0, 0},
		{"already captured", "CHECKOUT.ORDER.APPROVED", approved, false, 0, 1},
		{"wrong payer", "CHECKOUT.ORDER.APPROVED", approved, true, 0, 0},
		{"wrong payee", "CHECKOUT.ORDER.APPROVED", approved, true, 0, 0},
		{"wrong order total", "CHECKOUT.ORDER.APPROVED", approved, true, 0, 0},
		{"wrong invoice", "CHECKOUT.ORDER.APPROVED", approved, true, 0, 0},
		{"pending capture", "CHECKOUT.ORDER.APPROVED", approved, true, 1, 0},
		{"completed", "PAYMENT.CAPTURE.COMPLETED", completed, false, 0, 1},
		{"wrong capture", "PAYMENT.CAPTURE.COMPLETED", strings.Replace(completed, "CAP1", "CAP2", 1), true, 0, 0},
		{"paypal refund", "PAYMENT.CAPTURE.REFUNDED", `{"status":"COMPLETED","id":"REF1",` + money + `,"links":[{"rel":"up","href":"https://api-m.paypal.com/v2/payments/captures/CAP1"}]}`, false, 0, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			provider, orderID, charge := "paypal", "ORDER1", "CAP1"
			if strings.HasPrefix(tc.kind, "checkout.") || strings.HasPrefix(tc.kind, "refund.") {
				provider, orderID, charge = "stripe", "cs_live_1", "pi_1"
			}
			writes, captures := 0, 0
			httpClient = &http.Client{Transport: checkoutTransport(func(r *http.Request) (*http.Response, error) {
				var out string
				var input map[string]any
				if strings.HasPrefix(r.URL.Path, "/rpc/") {
					if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
						t.Fatal(err)
					}
					if input["p_provider"] != provider || input["p_merchant"] != merchant {
						t.Fatal(input)
					}
				}
				switch r.URL.Path {
				case "/rpc/siren_usage_order":
					if input["p_provider_id"] != orderID {
						t.Fatal(input)
					}
					out = fmt.Sprintf(`{"provider":"%s","merchant":"%s","provider_customer":"buyer","amount_minor":101,"currency":"USD","obligation":"%s","order_paid":%t,"paid_charge":"CAP1"}`, provider, merchant, ref, tc.name == "replay")
				case "/v1/notifications/verify-webhook-signature":
					var body map[string]any
					if json.NewDecoder(r.Body).Decode(&body) != nil || body["webhook_id"] != "usage-hook" || object(body["webhook_event"])["id"] != "evt" {
						t.Fatal("wrong PayPal destination")
					}
					out = `{"verification_status":"SUCCESS"}`
				case "/v1/oauth2/token":
					out = `{"app_id":"app","access_token":"token"}`
				case "/v2/checkout/orders/ORDER1":
					if r.Method != "GET" || r.Header.Get("Authorization") != "Bearer token" {
						t.Fatal("invalid order lookup")
					}
					out = paypalOrder
					switch tc.name {
					case "wrong payer":
						out = strings.Replace(out, "buyer", "other", 1)
					case "wrong payee":
						out = strings.Replace(out, merchant, "other", 1)
					case "wrong order total":
						out = strings.Replace(out, "1.01", "1.02", 1)
					case "wrong invoice":
						out = strings.Replace(out, "invoice_id", "other", 1)
					}
					if captures == 1 || tc.kind == "PAYMENT.CAPTURE.COMPLETED" || tc.name == "already captured" {
						out = strings.Replace(out, "APPROVED", "COMPLETED", 1)
						out = strings.Replace(out, `"reference_id"`, capture+`,"reference_id"`, 1)
						if tc.name == "pending capture" {
							out = strings.Replace(out, `"id":"CAP1","status":"COMPLETED"`, `"id":"CAP1","status":"PENDING"`, 1)
						}
					}
				case "/v2/checkout/orders/ORDER1/capture":
					captures++
					if r.Method != "POST" || r.Header.Get("PayPal-Request-Id") != "capture-ORDER1" {
						t.Fatal("missing capture idempotency")
					}
					out = `{"id":"ORDER1","status":"COMPLETED"}`
				case "/rpc/siren_usage_event":
					writes++
					if input["p_charge"] != charge || input["p_amount_minor"] != float64(101) || input["p_currency"] != "USD" {
						t.Fatal(input)
					}
					if strings.HasSuffix(tc.name, "refund") {
						if input["p_kind"] != "refunded" || input["p_provider_id"] != "" || input["p_customer"] != "" {
							t.Fatal(input)
						}
					} else if input["p_kind"] != "paid" || input["p_provider_id"] != orderID || input["p_customer"] != "buyer" {
						t.Fatal(input)
					}
					out = `{"result":"accepted"}`
					if tc.name == "async replay" {
						out = `{"result":"replay"}`
					}
				default:
					t.Fatal(r.URL.Path)
				}
				return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(out))}, nil
			})}
			payload := fmt.Sprintf(`{"id":"evt","event_type":"%s","resource":%s}`, tc.kind, tc.resource)
			if provider == "stripe" {
				payload = fmt.Sprintf(`{"id":"evt","livemode":true,"type":"%s","data":{"object":%s}}`, tc.kind, tc.resource)
			}
			deliver := func(secret string) int {
				req := httptest.NewRequest(http.MethodPost, "/payment/v1/webhooks/software/usage/"+provider, strings.NewReader(payload))
				if provider == "stripe" {
					signed := stripehook.GenerateTestSignedPayload(&stripehook.UnsignedPayload{Payload: []byte(payload), Secret: secret})
					req.Header.Set("Stripe-Signature", signed.Header)
				}
				w := httptest.NewRecorder()
				registryHTTPHandler(w, req)
				return w.Code
			}
			if provider == "stripe" && deliver("other-destination") != 401 {
				t.Fatal("accepted wrong destination")
			}
			want := 200
			if tc.fail {
				want = 503
			}
			if code := deliver("usage-secret"); code != want || writes != tc.writes || captures != tc.captures {
				t.Fatalf("status=%d writes=%d captures=%d", code, writes, captures)
			}
		})
	}
}
