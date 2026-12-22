package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestSoftwareSandboxHTTP(t *testing.T) {
	oldClient, oldAuth, oldRW, oldJWT := httpClient, authURL, rwURL, jwtSecret
	defer func() { httpClient, authURL, rwURL, jwtSecret = oldClient, oldAuth, oldRW, oldJWT }()
	authURL, rwURL, jwtSecret = "https://auth.invalid", "https://payments.invalid", "12345678901234567890123456789012"
	const payer = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
	const bill = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
	const valid = `{"provider":"stripe","obligation_id":"` + bill + `"}`
	const hosted = "https://checkout.stripe.com/c/pay/cs_test_fixture"
	var calls []string
	httpClient = &http.Client{Transport: checkoutTransport(func(r *http.Request) (*http.Response, error) {
		calls = append(calls, r.URL.Path)
		var result string
		switch r.URL.Path {
		case "/v2/me":
			result = `{"identity":{"subject":"` + payer + `","organizations":[{"tenantRef":"group","role":"member"}]}}`
		case "/rpc/software_sandbox_reserve", "/rpc/software_sandbox_save":
			var args map[string]string
			if err := json.NewDecoder(r.Body).Decode(&args); err != nil {
				t.Fatal(err)
			}
			if args["p_tenant"] != "group" || args["p_payer"] != "re8ch:user:"+payer || args["p_id"] != bill || args["p_merchant"] != "group-store" || args["p_provider"] != "stripe" {
				t.Fatal("incorrect reservation scope")
			}
			if strings.HasSuffix(r.URL.Path, "save") {
				if args["p_revision"] != "v1" || args["p_approval_url"] != hosted || args["p_provider_id"] != "cs_test_fixture" {
					t.Fatal("incorrect persistence")
				}
				result = `{"saved":true}`
			} else {
				result = `{"id":"` + bill + `","tenant":"group","payer":"re8ch:user:` + payer + `","merchant":"group-store","revision":"v1","provider":"stripe","mode":"usage","period":"2026-11","closeout":"c1","amount_minor":"240"}`
			}
		case "/v1/checkout/sessions":
			if r.FormValue("line_items[0][price_data][unit_amount]") != "240" {
				t.Fatal("missing server amount")
			}
			result = `{"id":"cs_test_fixture","url":"` + hosted + `","livemode":false,"client_reference_id":"` + r.FormValue("client_reference_id") + `"}`
		default:
			t.Fatal("unexpected request")
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(result))}, nil
	})}
	run := func(tenant, body string, want int) {
		t.Helper()
		calls = nil
		req := httptest.NewRequest("POST", "/payment/v1/sandbox/software-checkouts", strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer fixture")
		req.Header.Set("X-RE8CH-Tenant", tenant)
		w := httptest.NewRecorder()
		registryHTTPHandler(w, req)
		if w.Code != want {
			t.Fatalf("got %d: %s", w.Code, w.Body)
		}
		if want != 200 && len(calls) > 1 {
			t.Fatal("unexpected external call")
		}
		if want == 200 && (!strings.Contains(w.Body.String(), "approval_required") || !strings.Contains(w.Body.String(), hosted) || strings.Join(calls, ",") != "/v2/me,/rpc/software_sandbox_reserve,/v1/checkout/sessions,/rpc/software_sandbox_save") {
			t.Fatalf("checkout flow: %v", calls)
		}
	}
	t.Setenv("SOFTWARE_SANDBOX_MERCHANT", "group-store")
	t.Setenv("SOFTWARE_SANDBOX_CHECKOUT", "disabled")
	run("group", valid, 404)
	t.Setenv("SOFTWARE_SANDBOX_CHECKOUT", "enabled")
	t.Setenv("STRIPE_SANDBOX_RESTRICTED_KEY", "not-a-test-key")
	run("group", valid, 503)
	t.Setenv("STRIPE_SANDBOX_RESTRICTED_KEY", "rk_test_fixture")
	run("other", valid, 403)
	run("group", valid[:len(valid)-1]+`,"amount_minor":1}`, 400)
	run("group", valid, 200)
}
