package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestRegistryHTTPHealth(t *testing.T) {
	w := httptest.NewRecorder()
	registryHTTPHandler(w, httptest.NewRequest(http.MethodGet, "/payment/v1/healthz", nil))
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"ok":true`) {
		t.Fatalf("status=%d body=%s", w.Code, w.Body.String())
	}
}

func TestRegistryOpenAPIIsPublic(t *testing.T) {
	w := httptest.NewRecorder()
	registryHTTPHandler(w, httptest.NewRequest(http.MethodGet, "/payment/v1/openapi.yaml", nil))
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "operationId: registerCreditService") ||
		!strings.Contains(w.Header().Get("Content-Type"), "application/yaml") {
		t.Fatalf("status=%d content-type=%q body=%s", w.Code, w.Header().Get("Content-Type"), w.Body.String())
	}
}

func TestRegistryHTTPBodyLimit(t *testing.T) {
	w := httptest.NewRecorder()
	registryHTTPHandler(w, httptest.NewRequest(http.MethodPost, "/payment/v1/payments", strings.NewReader(strings.Repeat("x", 1<<20+1))))
	if w.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("status=%d, want 413", w.Code)
	}
}

func TestRegistryHTTPReadinessChecksBillingDatabase(t *testing.T) {
	oldRO, oldSecret := billingROURL, billingSecret
	defer func() { billingROURL, billingSecret = oldRO, oldSecret }()
	billingSecret = "readiness-test-secret"
	ready := true
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/rpc/billing_ready" {
			t.Errorf("unexpected readiness RPC: %s", r.URL.Path)
		}
		if ready {
			_, _ = w.Write([]byte(`{"ok":true}`))
		} else {
			w.WriteHeader(http.StatusServiceUnavailable)
		}
	}))
	defer server.Close()
	billingROURL = server.URL
	for _, want := range []int{http.StatusOK, http.StatusServiceUnavailable} {
		ready = want == http.StatusOK
		w := httptest.NewRecorder()
		registryHTTPHandler(w, httptest.NewRequest(http.MethodGet, "/payment/v1/readyz", nil))
		if w.Code != want {
			t.Fatalf("status=%d, want %d", w.Code, want)
		}
	}
}

func TestDirectProviderWebhookRoutesFailClosedUntilConfigured(t *testing.T) {
	for _, path := range []string{"/payment/v1/webhooks/stripe", "/payment/v1/webhooks/paypal"} {
		w := httptest.NewRecorder()
		registryHTTPHandler(w, httptest.NewRequest(http.MethodPost, path, strings.NewReader(`{}`)))
		if w.Code != http.StatusServiceUnavailable {
			t.Fatalf("%s returned %d, want 503", path, w.Code)
		}
	}
}

func TestSandboxTopupChannels(t *testing.T) {
	const payer = "11111111-1111-4111-8111-111111111111"
	auth := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v2/me" || r.Header.Get("Cookie") != "" || r.Header.Get("Authorization") != "Bearer fixture" {
			t.Error("unexpected identity request")
			w.WriteHeader(401)
			return
		}
		w.Write([]byte(`{"identity":{"subject":"` + payer + `","organizations":[{"tenantRef":"example","role":"member"},{"tenantRef":"other","role":"member"}]}}`))
	}))
	defer auth.Close()
	old := authURL
	defer func() { authURL = old }()
	authURL = auth.URL
	call := func(method, tenant, token string, want int) string {
		t.Helper()
		r := httptest.NewRequest(method, "/payment/v1/sandbox/topup-channels", nil)
		r.Header.Set("X-RE8CH-Tenant", tenant)
		r.Header.Set("Authorization", token)
		r.Header.Set("Cookie", "session=test")
		w := httptest.NewRecorder()
		registryHTTPHandler(w, r)
		if w.Code != want || w.Header().Get("Cache-Control") != "no-store" {
			t.Fatalf("got %d want %d %s", w.Code, want, w.Body.String())
		}
		return w.Body.String()
	}
	const token = "Bearer fixture"
	t.Setenv("PAYMENT_NILE_SANDBOX", "false")
	call("GET", "example", token, 404)
	t.Setenv("PAYMENT_NILE_SANDBOX", "true")
	t.Setenv("PAYMENT_NILE_TENANT", "example")
	t.Setenv("PAYMENT_NILE_PAYER_UUID", "")
	call("POST", "example", token, 405)
	call("GET", "example", "", 401)
	call("GET", "example", token, 403)
	t.Setenv("PAYMENT_NILE_PAYER_UUID", payer)
	for _, tenant := range []string{"", "other", "unrelated"} {
		call("GET", tenant, token, 403)
	}
	body := call("GET", "example", token, 200)
	if strings.Contains(body, payer) || !strings.Contains(body, `"sandbox":true`) || !strings.Contains(body, "https://api.re8ch.com/commerce/v1/crypto/checkout") {
		t.Fatal(body)
	}
}
