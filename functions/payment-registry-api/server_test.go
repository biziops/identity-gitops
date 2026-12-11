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
