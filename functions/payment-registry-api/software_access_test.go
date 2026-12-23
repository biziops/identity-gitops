package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestSoftwareAccessBoundaries(t *testing.T) {
	client, auth, db, ro, key, bkey := httpClient, authURL, rwURL, billingROURL, jwtSecret, billingSecret
	defer func() {
		httpClient, authURL, rwURL, billingROURL, jwtSecret, billingSecret = client, auth, db, ro, key, bkey
	}()
	authURL, rwURL, billingROURL = "https://auth.invalid", "https://db.invalid", "https://billing.invalid"
	jwtSecret, billingSecret = "test-payment-secret", "test-billing-secret"
	t.Setenv("SOFTWARE_LIVE_CHECKOUT", "enabled")
	t.Setenv("SOFTWARE_STRIPE_ACCOUNT", "acct_fixture")
	t.Setenv("SOFTWARE_STRIPE_RESTRICTED_KEY", "rk_live_fixture")
	t.Setenv("SOFTWARE_STRIPE_SIGNING_SECRET", "whsec_fixture")
	const buyer = "11111111-1111-4111-8111-111111111111"
	const supplier = "22222222-2222-4222-8222-222222222222"
	const ref = "33333333-3333-4333-8333-333333333333"
	const payer = "re8ch:user:" + buyer
	const checkout = "software-checkouts"
	const consumer = "software-access?service=" + sirenService + "&plan=" + sirenMonthly
	const provider = "software-access/provider"
	for _, tc := range []struct {
		name, route, group string
		code               int
		calls              string
		allow              bool
	}{
		{"approved", checkout, "org:member", 200, "contract quota access stripe", false},
		{"different agreement", checkout, "org:member", 404, "contract quota", false},
		{"missing payment consent", checkout, "org:member", 404, "contract quota access", false},
		{"unsigned", checkout, "org:member", 404, "contract", false},
		{"expired", checkout, "org:member", 502, "contract quota access", false},
		{"too soon", checkout, "org:member", 502, "contract quota access", false},
		{"too late", checkout, "org:member", 502, "contract quota access", false},
		{"no consent", checkout, "org:member", 404, "contract quota", false},
		{"other contract tenant", checkout, "other:owner", 403, "", false},
		{"consumer wrong tenant", consumer, "other:admin", 403, "", false},
		{"consumer quota denied", consumer, "org:member", 200, "quota", false},
		{"consumer unpaid", consumer, "org:member", 200, "quota access", false},
		{"consumer paid", consumer, "org:member", 200, "quota access", true},
		{"consumer as provider", provider, "org:billing", 403, "", false},
		{"provider member", provider, "siren-observer:member", 403, "", false},
		{"provider unpaid", provider, "siren-observer:billing", 200, "provider access", false},
		{"provider quota denied", provider, "siren-observer:billing", 200, "provider", false},
		{"wrong quota tenant", provider, "siren-observer:billing", 200, "provider", false},
		{"wrong proof", provider, "siren-observer:billing", 200, "provider", false},
		{"provider allowed", provider, "siren-observer:billing", 200, "provider access", true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var calls []string
			ttl := time.Hour
			switch tc.name {
			case "expired":
				ttl = -time.Minute
			case "too soon":
				ttl = 20 * time.Minute
			case "too late":
				ttl = 25 * time.Hour
			}
			expires := time.Now().Add(ttl).Unix()
			actor := buyer
			if tc.route == provider {
				actor = supplier
			}
			httpClient = &http.Client{Transport: checkoutTransport(func(r *http.Request) (*http.Response, error) {
				var body map[string]any
				if strings.HasPrefix(r.URL.Path, "/rpc/") {
					if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
						t.Fatal(err)
					}
					if body["p_tenant"] != "org" || r.Header.Get("Authorization") == "Bearer caller" {
						t.Fatal("incorrect RPC scope")
					}
					if strings.HasPrefix(r.URL.Path, "/rpc/siren_") {
						if r.URL.Host != "billing.invalid" || body["p_actor"] != actor || fmt.Sprint(body["p_tenants"]) != "["+strings.Split(tc.group, ":")[0]+"]" || body["p_plan"] != sirenMonthly {
							t.Fatal(body)
						}
					} else if r.URL.Host != "db.invalid" || body["p_payer"] != payer {
						t.Fatal(body)
					}
				}
				proof := fmt.Sprintf(`{"quota_id":"%s","obligation_id":"%s","signed_contract":"signed_A"}`, ref, buyer)
				if tc.name == "wrong proof" {
					proof = strings.Replace(proof, ref, buyer, 1)
				}
				var out string
				switch r.URL.Path {
				case "/v2/me":
					if r.Header.Get("Authorization") != "Bearer caller" {
						t.Fatal("unexpected identity")
					}
					out = fmt.Sprintf(`{"identity":{"subject":"%s","groups":["tenant:%s"]}}`, actor, tc.group)
				case "/rpc/software_contract_checkout":
					calls = append(calls, "contract")
					if body["p_reference"] != ref {
						t.Fatal(body)
					}
					out = fmt.Sprintf(`{"signed_contract":"signed_A","provider":"stripe","merchant":"acct_fixture","plan":"siren-monthly-v1","service":"siren-observer/observability.v1","provider_plan":"price_fixture","customer":"cus_fixture","amount_minor":900,"currency":"USD","checkout_expires":%d}`, expires)
					if tc.name == "unsigned" {
						out = "{}"
					}
				case "/rpc/siren_consumer_quota":
					calls = append(calls, "quota")
					out = fmt.Sprintf(`{"proof":`+proof+`,"provider":"stripe","merchant":"acct_fixture","provider_customer":"cus_fixture","signed_contract":"signed_A","allowed":%t}`, tc.name != "no consent" && tc.name != "consumer quota denied")
					if tc.name == "different agreement" {
						out = strings.ReplaceAll(out, "signed_A", "signed_B")
					}
				case "/rpc/software_quota_state":
					calls = append(calls, "access")
					if body["p_plan"] != sirenMonthly || object(body["p_proof"])["quota_id"] != ref || (tc.route == checkout && body["p_reference"] != ref) || (tc.route != checkout && body["p_reference"] != nil) {
						t.Fatal(body)
					}
					out = fmt.Sprintf(`{"allowed":%t,"checkout_ready":%t}`, tc.route != checkout && !strings.HasSuffix(tc.name, "unpaid"), tc.route == checkout && tc.name != "missing payment consent")
				case "/rpc/siren_software_quota":
					calls = append(calls, "provider")
					if body["p_payer"] != payer {
						t.Fatal(body)
					}
					tenant := "org"
					if tc.name == "wrong quota tenant" {
						tenant = "other"
					}
					out = fmt.Sprintf(`{"proof":`+proof+`,"allowed":%t,"tenant":"%s","payer":"%s","plan":"%s","quota_id":"%s","obligation_id":"%s"}`, tc.name != "provider quota denied", tenant, payer, sirenMonthly, ref, buyer)
				case "/v1/checkout/sessions":
					calls = append(calls, "stripe")
					if r.URL.Host != "api.stripe.com" || r.Method != "POST" || r.Header.Get("Authorization") != "Bearer rk_live_fixture" || r.Header.Get("Idempotency-Key") != ref {
						t.Fatal("unexpected Stripe request")
					}
					for k, v := range map[string]string{"mode": "subscription", "customer": "cus_fixture", "client_reference_id": ref, "subscription_data[metadata][obligation]": ref, "line_items[0][price]": "price_fixture", "expires_at": fmt.Sprint(expires)} {
						if r.FormValue(k) != v {
							t.Fatal(k, r.FormValue(k))
						}
					}
					out = fmt.Sprintf(`{"id":"cs_live_fixture","url":"https://checkout.stripe.com/c/pay/cs_live_fixture","client_reference_id":"%s","livemode":true}`, ref)
				default:
					t.Fatal(r.URL.Path)
				}
				return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(out))}, nil
			})}
			method, payload := "POST", `{"reference":"`+ref+`"}`
			switch tc.route {
			case consumer:
				method, payload = "GET", ""
			case provider:
				payload = fmt.Sprintf(`{"tenant":"org","payer":"%s","service":"%s","plan":"%s"}`, payer, sirenService, sirenMonthly)
			}
			req := httptest.NewRequest(method, "/payment/v1/"+tc.route, strings.NewReader(payload))
			req.Header.Set("Authorization", "Bearer caller")
			req.Header.Set("X-RE8CH-Tenant", "org")
			w := httptest.NewRecorder()
			registryHTTPHandler(w, req)
			if strings.Contains(w.Body.String(), "signed_A") {
				t.Fatal("private proof leaked")
			}
			if w.Code != tc.code || strings.Join(calls, " ") != tc.calls {
				t.Fatalf("status=%d calls=%v body=%s", w.Code, calls, w.Body.String())
			}
			if w.Code != 200 {
				return
			}
			var result map[string]any
			if err := json.Unmarshal(w.Body.Bytes(), &result); err != nil {
				t.Fatal(err)
			}
			if tc.route == checkout {
				if result["environment"] != "live" || result["status"] != "approval_required" || result["approval_url"] != "https://checkout.stripe.com/c/pay/cs_live_fixture" {
					t.Fatal(result)
				}
			} else if result["allowed"] != tc.allow || (!tc.allow && len(result) != 1) || (tc.route == provider && tc.allow && result["quota_id"] != ref) {
				t.Fatal(result)
			}
		})
	}
}
