package main

import (
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
)

const planFixture = `{"id":"P-1","product_id":"PROD-A","status":"ACTIVE","quantity_supported":false,"billing_cycles":[{"tenure_type":"REGULAR","total_cycles":0,"frequency":{"interval_unit":"MONTH","interval_count":1},"pricing_scheme":{"fixed_price":{"currency_code":"USD","value":"9.00"}}}],"payment_preferences":{"payment_failure_threshold":1,"auto_bill_outstanding":false,"setup_fee":{"currency_code":"USD","value":"0.00"}}}`

func configureSirenPayPal(t *testing.T) {
	t.Setenv("SOFTWARE_PAYPAL_MERCHANT", "AAAAAAAAAAAAA")
	t.Setenv("SOFTWARE_PAYPAL_CLIENT_ID", "software-id")
	t.Setenv("SOFTWARE_PAYPAL_CLIENT_SECRET", "software-secret")
	t.Setenv("SOFTWARE_PAYPAL_APP_ID", "APP-A")
	t.Setenv("SOFTWARE_PAYPAL_SIREN_PLAN", "P-1")
	t.Setenv("SOFTWARE_PAYPAL_SIREN_PRODUCT", "PROD-A")
	t.Setenv("SOFTWARE_PAYPAL_WEBHOOK_ID", "software-hook")
}
func TestSirenPayPalCheckout(t *testing.T) {
	old, base, id, secret := httpClient, paypalURL, paypalClientID, paypalSecret
	defer func() { httpClient, paypalURL, paypalClientID, paypalSecret = old, base, id, secret }()
	paypalURL, paypalClientID, paypalSecret = "https://api-m.paypal.com", "id", "secret"
	configureSirenPayPal(t)
	const ref = "12345678-1234-1234-1234-123456789abc"
	m := liveMerchant("paypal")
	for _, tc := range []string{"approved", "app", "missing", "merchant", "payer", "expired", "wrong subscriber", "price", "product", "trial", "fee", "frequency", "threshold", "inactive"} {
		t.Run(tc, func(t *testing.T) {
			bill := softwareBill{Contract: ref, ID: ref, Mode: "subscription", Customer: "BBBBBBBBBBBBB", Plan: "P-1", Expires: time.Now().Unix() + 3600}
			plan := planFixture
			switch tc {
			case "app":
				t.Setenv("SOFTWARE_PAYPAL_APP_ID", "APP-B")
			case "missing":
				t.Setenv("SOFTWARE_PAYPAL_SIREN_PLAN", "")
			case "merchant":
				t.Setenv("SOFTWARE_PAYPAL_MERCHANT", "CCCCCCCCCCCCC")
			case "payer":
				bill.Customer = m.ID
			case "expired":
				bill.Expires = 0
			case "price":
				plan = strings.Replace(plan, "9.00", "9.01", 1)
			case "product":
				plan = strings.Replace(plan, "PROD-A", "PROD-B", 1)
			case "trial":
				plan = strings.Replace(plan, "REGULAR", "TRIAL", 1)
			case "fee":
				plan = strings.Replace(plan, "0.00", "1.00", 1)
			case "threshold":
				plan = strings.Replace(plan, `"payment_failure_threshold":1`, `"payment_failure_threshold":2`, 1)
			case "frequency":
				plan = strings.Replace(plan, "MONTH", "DAY", 1)
			case "inactive":
				plan = strings.Replace(plan, "ACTIVE", "INACTIVE", 1)
			}
			httpClient = &http.Client{Transport: checkoutTransport(func(r *http.Request) (*http.Response, error) {
				var out string
				switch r.Method + " " + r.URL.Path {
				case "POST /v1/oauth2/token":
					out = `{"access_token":"token","app_id":"APP-A"}`
				case "GET /v1/billing/plans/P-1":
					out = plan
				case "POST /v1/billing/subscriptions":
					var body map[string]any
					if (tc != "approved" && tc != "wrong subscriber") || json.NewDecoder(r.Body).Decode(&body) != nil || body["custom_id"] != ref || body["plan_id"] != "P-1" || r.Header.Get("PayPal-Request-Id") != ref {
						t.Fatal("unexpected checkout")
					}
					out = `{"id":"I-1","status":"APPROVAL_PENDING","links":[{"rel":"approve","href":"https://www.paypal.com/webapps/billing/subscriptions?ba_token=ABC"}]}`
					if tc == "wrong subscriber" {
						out = `{"status":"APPROVAL_PENDING","subscriber":{"payer_id":"CCCCCCCCCCCCC"}}`
					}
				default:
					t.Fatal(r.URL.Path)
				}
				return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(out))}, nil
			})}
			a, err := m.paypal(bill)
			if tc == "approved" {
				if err != nil || !m.valid(a, bill.Mode) {
					t.Fatal(a, err)
				}
			} else if err == nil {
				t.Fatal("unexpected acceptance")
			}
		})
	}
}

func TestSoftwareNeverBorrowsLegacyPayPalCredentials(t *testing.T) {
	oldID, oldSecret := paypalClientID, paypalSecret
	defer func() { paypalClientID, paypalSecret = oldID, oldSecret }()
	paypalClientID, paypalSecret = "legacy", "legacy"
	t.Setenv("SOFTWARE_PAYPAL_CLIENT_ID", "")
	t.Setenv("SOFTWARE_PAYPAL_CLIENT_SECRET", "")
	if _, err := paypalTokenForApp("APP-A"); err == nil {
		t.Fatal("missing software credentials accepted")
	}
}
