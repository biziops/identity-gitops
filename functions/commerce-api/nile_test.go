package main

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"
)

type nileTransport func(*http.Request) (*http.Response, error)

func (t nileTransport) RoundTrip(r *http.Request) (*http.Response, error) { return t(r) }

func TestNileRecharge(t *testing.T) {
	const payer = "11111111-1111-4111-8111-111111111111"
	const transfer = "22222222-2222-4222-8222-222222222222"
	const order = "33333333-3333-4333-8333-333333333333"
	sender, receiver := "41"+strings.Repeat("a", 40), "41"+strings.Repeat("b", 40)
	tenant := "example"
	auth := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Cookie") != "" || r.Header.Get("Authorization") != "Bearer fixture" {
			t.Error("identity boundary")
		}
		switch r.URL.Path {
		case "/v2/me":
			fmt.Fprintf(w, `{"identity":{"subject":"%s"}}`, payer)
		case "/v2/catalog-context":
			fmt.Fprintf(w, `{"userId":"%s","activeTenantRef":"%s","memberships":[{"tenantRef":"%s","status":"active"}]}`, payer, tenant, tenant)
		default:
			t.Error("unexpected auth path")
		}
	}))
	defer auth.Close()
	t.Setenv("RE8CH_AUTH_BASE_URL", auth.URL)
	t.Setenv("COMMERCE_NILE_SANDBOX", "false")
	t.Setenv("COMMERCE_NILE_PAYER_UUID", payer)
	t.Setenv("COMMERCE_NILE_TENANT", "example")
	t.Setenv("COMMERCE_NILE_SENDER", sender)
	t.Setenv("COMMERCE_NILE_RECEIVER", receiver)
	tx := strings.Repeat("e", 64)
	sample := nileOrder{ID: transfer, Order: order, Actor: payer, Token: nileToken, Sender: sender, Recipient: receiver, Units: "1000000", Expires: time.Now().Add(time.Minute), State: "requested"}
	original := nileClient
	defer func() { nileClient = original }()
	forwarded := 0
	redirect := false
	nileClient = &http.Client{CheckRedirect: original.CheckRedirect, Transport: nileTransport(func(r *http.Request) (*http.Response, error) {
		forwarded++
		if !strings.HasPrefix(r.URL.String(), nileBase+"orders") || r.Header.Get("Authorization") != "Bearer fixture" || r.Header.Get("Cookie") != "" || r.Header.Get("X-RE8CH-Tenant") != "" {
			t.Fatal("unexpected upstream request")
		}
		if redirect {
			return &http.Response{StatusCode: 302, Header: http.Header{"Location": []string{"https://invalid.example"}}, Body: http.NoBody}, nil
		}
		if r.Method == "POST" && r.URL.String() == nileBase+"orders" && r.Header.Get("Idempotency-Key") != "test-key" {
			t.Fatal("lost key")
		}
		raw, _ := json.Marshal(sample)
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(string(raw)))}, nil
	})}
	call := func(path, body string, want int) string {
		t.Helper()
		method := "GET"
		if body != "" {
			method = "POST"
		}
		r := httptest.NewRequest(method, "/commerce/v1/crypto/"+path, strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer fixture")
		r.Header.Set("Cookie", "session=not-forwarded")
		r.Header.Set("X-RE8CH-Tenant", "other")
		r.Header.Set("Idempotency-Key", "test-key")
		w := httptest.NewRecorder()
		commerceHTTPHandler(w, r)
		if w.Code != want {
			t.Fatalf("%s got %d want %d %s", path, w.Code, want, w.Body.String())
		}
		return w.Body.String()
	}
	call("channels", "", 404)
	t.Setenv("COMMERCE_NILE_SANDBOX", "true")
	call("payouts", "{}", 404)
	call("orders", `{"amount":1}`, 400)
	call("orders/"+transfer+"/receipts", `{"txid":"bad","index":0}`, 400)
	tenant = "admin"
	call("orders", "{}", 403)
	tenant = "example"
	t.Setenv("COMMERCE_NILE_PAYER_UUID", order)
	call("orders", "{}", 403)
	t.Setenv("COMMERCE_NILE_PAYER_UUID", payer)
	if !strings.Contains(call("channels", "", 200), "usdt_tron_nile") || forwarded != 0 {
		t.Fatal("discovery or denial reached upstream")
	}
	call("orders", "{}", 200)
	call("orders/"+transfer, "", 200)
	sample.Tx = &tx
	call("orders/"+transfer+"/receipts", fmt.Sprintf(`{"txid":"%s","index":0}`, tx), 200)
	sample.State = "confirmed"
	call("orders/"+transfer, "", 502)
	now := time.Now()
	sample.Confirmed = &now
	call("orders/"+transfer, "", 200)
	call("orders/"+order, "", 502)
	snapshot := sample
	for _, alter := range []func(*nileOrder){func(o *nileOrder) { o.Actor = order }, func(o *nileOrder) { o.Token = sender }, func(o *nileOrder) { o.Recipient = sender }, func(o *nileOrder) { o.Units = "1" }} {
		sample = snapshot
		alter(&sample)
		call("orders/"+transfer, "", 502)
	}
	redirect = true
	call("orders/"+transfer, "", 503)
	saved := nileCheckoutPath
	defer func() { nileCheckoutPath = saved }()
	nileCheckoutPath = t.TempDir() + "/page.html"
	page := []byte("<style>body{}</style><script>void 0</script>")
	if err := os.WriteFile(nileCheckoutPath, page, 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("COMMERCE_NILE_CHECKOUT_SHA256", "invalid")
	call("checkout", "", 503)
	t.Setenv("COMMERCE_NILE_CHECKOUT_SHA256", fmt.Sprintf("%x", sha256.Sum256(page)))
	if call("checkout", "", 200) != string(page) {
		t.Fatal("checkout content")
	}
}
