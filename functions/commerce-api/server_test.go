package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestCommerceHTTPHandlerHealth(t *testing.T) {
	r := httptest.NewRequest(http.MethodGet, "/commerce/v1/healthz", nil)
	w := httptest.NewRecorder()
	commerceHTTPHandler(w, r)
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"ok":true`) {
		t.Fatalf("health response: status=%d body=%s", w.Code, w.Body.String())
	}
}

func TestCommerceOpenAPIIsPublic(t *testing.T) {
	w := httptest.NewRecorder()
	commerceHTTPHandler(w, httptest.NewRequest(http.MethodGet, "/commerce/v1/openapi.yaml", nil))
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "operationId: listCommerceOrders") ||
		!strings.Contains(w.Header().Get("Content-Type"), "application/yaml") {
		t.Fatalf("status=%d content-type=%q body=%s", w.Code, w.Header().Get("Content-Type"), w.Body.String())
	}
}

func TestCommerceHTTPHandlerRejectsOversizeBody(t *testing.T) {
	r := httptest.NewRequest(http.MethodPost, "/commerce/v1/orders", strings.NewReader(strings.Repeat("x", 1<<20+1)))
	w := httptest.NewRecorder()
	commerceHTTPHandler(w, r)
	if w.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("status=%d, want 413", w.Code)
	}
}

func TestCommerceReadinessRequiresDatabase(t *testing.T) {
	t.Setenv("COMMERCE_JWT_SECRET", "")
	r := httptest.NewRequest(http.MethodGet, "/commerce/v1/readyz", nil)
	w := httptest.NewRecorder()
	commerceHTTPHandler(w, r)
	if w.Code != http.StatusServiceUnavailable {
		t.Fatalf("status=%d, want 503", w.Code)
	}
}
