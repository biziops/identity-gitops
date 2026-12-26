package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	stripehook "github.com/stripe/stripe-go/v84/webhook"
)

func TestStripeSoftwareLifecycle(t *testing.T) {
	oldClient, oldRW, oldJWT := httpClient, rwURL, jwtSecret
	defer func() { httpClient, rwURL, jwtSecret = oldClient, oldRW, oldJWT }()
	rwURL, jwtSecret = "https://payments.invalid", "12345678901234567890123456789012"
	const secret = "whsec_fixture"
	t.Setenv("SOFTWARE_STRIPE_SIGNING_SECRET", secret)
	t.Setenv("SOFTWARE_STRIPE_ACCOUNT", "acct_fixture")
	t.Setenv("SOFTWARE_STRIPE_RESTRICTED_KEY", "rk_live_fixture")
	bound := false
	var writes []string
	httpClient = &http.Client{Transport: checkoutTransport(func(r *http.Request) (*http.Response, error) {
		result := `{"result":"accepted"}`
		switch r.URL.Path {
		case "/rpc/software_access_claim":
			bound = true
		case "/rpc/software_access_binding":
			result = `{}`
			if bound {
				result = `{"subscription":"sub_A","customer":"cus_A","provider_plan":"price_A","amount_minor":900,"period_months":1,"currency":"USD"}`
			}
		case "/rpc/software_access_event":
			var fields map[string]any
			if err := json.NewDecoder(r.Body).Decode(&fields); err != nil {
				t.Fatal(err)
			}
			kind := text(fields["p_kind"])
			if (kind == "paid" || kind == "refunded") && fields["p_charge"] != "pi_A" {
				t.Fatal(fields)
			}
			if kind == "refunded" && fields["p_event"] != "refund:re_A" {
				t.Fatal(fields)
			}
			if len(writes) == 1 && kind == "paid" {
				result = `{"result":"replay"}`
			}
			writes = append(writes, kind)
		case "/v1/invoices/in_A":
			if r.URL.Host != "api.stripe.com" || r.URL.Query().Get("expand[]") != "payments" {
				t.Fatal(r.URL)
			}
			result = `{"id":"in_A","livemode":true,"subscription":"sub_A","customer":"cus_A","status":"paid","currency":"usd","amount_paid":900,"payments":{"data":[{"status":"paid","payment":{"payment_intent":"pi_A"}}]}}`
		default:
			t.Fatal(r.URL)
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(result))}, nil
	})}
	run := func(kind, obj, key string, live bool, want int) {
		t.Helper()
		raw, err := json.Marshal(map[string]any{"id": "evt_" + kind, "livemode": live, "type": kind, "data": map[string]any{"object": json.RawMessage(obj)}})
		if err != nil {
			t.Fatal(err)
		}
		signed := stripehook.GenerateTestSignedPayload(&stripehook.UnsignedPayload{Payload: raw, Secret: key})
		req := httptest.NewRequest("POST", "/payment/v1/webhooks/software/stripe", strings.NewReader(string(raw)))
		req.Header.Set("Stripe-Signature", signed.Header)
		w := httptest.NewRecorder()
		registryHTTPHandler(w, req)
		if w.Code != want {
			t.Fatalf("%s: %d %s", kind, w.Code, w.Body)
		}
	}
	const paid = "invoice.payment_succeeded"
	const invoice = `{"id":"in_A","parent":{"subscription_details":{"subscription":"sub_A"}},"customer":"cus_A","status":"paid","amount_remaining":0,"amount_paid":900,"currency":"usd","lines":{"data":[{"pricing":{"price_details":{"price":"price_A"}},"period":{"start":1700000000,"end":1702592000}}]}}`
	run(paid, invoice, "wrong", true, 401)
	run(paid, invoice, secret, false, 401)
	run(paid, invoice, secret, true, 503)
	run("checkout.session.completed", `{"mode":"subscription","id":"cs_live_A","customer":"cus_A","subscription":"sub_A","metadata":{"provider_plan":"price_A"},"client_reference_id":"bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"}`, secret, true, 200)
	if len(writes) != 0 {
		t.Fatal("claim granted access")
	}
	for _, value := range []string{"900", "usd", "price_A", "cus_A"} {
		run(paid, strings.Replace(invoice, value, "100", 1), secret, true, 503)
	}
	run(paid, invoice, secret, true, 200)
	run(paid, invoice, secret, true, 200)
	run("invoice.payment_failed", invoice, secret, true, 200)
	run("refund.updated", `{"id":"re_A","status":"succeeded","created":1700001000,"currency":"usd","amount":900,"payment_intent":"pi_A"}`, secret, true, 200)
	run("customer.subscription.deleted", `{"id":"sub_A","customer":"cus_A","created":1700000000,"ended_at":1702592000}`, secret, true, 200)
	if strings.Join(writes, ",") != "paid,paid,failed,refunded,cancelled" {
		t.Fatal(writes)
	}
}
