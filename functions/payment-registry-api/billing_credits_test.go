package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestBillingCreditsOrganizationAuthorization(t *testing.T) {
	actor := "00000000-0000-0000-0000-000000000001"
	id := identity{Subject: "re8ch:user:" + actor,
		Groups: []string{"tenant:read-only:member", "tenant:org-test:billing"}}
	if !billingCanUse(map[string]any{"ownerKind": "organization", "ownerRef": "org-test"}, actor, id, true) {
		t.Fatal("billing member cannot manage organization wallet")
	}
	if billingCanUse(map[string]any{"ownerKind": "organization", "ownerRef": "read-only"}, actor, id, true) {
		t.Fatal("ordinary member can manage organization wallet")
	}
	if !billingCanUse(map[string]any{"ownerKind": "organization", "ownerRef": "read-only"}, actor, id, false) {
		t.Fatal("ordinary member cannot read organization wallet")
	}
}

func TestBillingTopupUsesTargetDatabase(t *testing.T) {
	t.Setenv("BILLING_CREDITS_ENABLED", "true")
	t.Setenv("WX_PAY_MCH_ID", "merchant-test")
	t.Setenv("WX_PAY_APP_ID", "app-test")
	oldAuth, oldRW, oldRO, oldSecret, oldBillingRW, oldBillingRO, oldBillingSecret := authURL, rwURL, roURL, jwtSecret, billingRWURL, billingROURL, billingSecret
	defer func() {
		authURL, rwURL, roURL, jwtSecret, billingRWURL, billingROURL, billingSecret = oldAuth, oldRW, oldRO, oldSecret, oldBillingRW, oldBillingRO, oldBillingSecret
	}()
	jwtSecret, billingSecret = "billing-test-secret", "billing-test-secret"
	const actor = "00000000-0000-0000-0000-000000000001"
	const wallet = "22222222-2222-4222-8222-222222222222"
	const order = "33333333-3333-4333-8333-333333333333"
	var calls []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls = append(calls, r.URL.Path)
		if r.URL.Path != "/v2/me" && r.Header.Get("Authorization") == "" {
			t.Error("missing payment service credential")
		}
		var body any
		switch r.URL.Path {
		case "/v2/me":
			body = map[string]any{"identity": map[string]any{"subject": actor, "issuer": "gotrue",
				"organizations": []map[string]string{{"tenantRef": "org-test", "role": "billing"}}}}
		case "/rpc/billing_wallet_get":
			body = map[string]any{"id": wallet, "ownerKind": "organization", "ownerRef": "org-test"}
		case "/rpc/billing_topup_prepare":
			body = map[string]any{"orderId": order, "walletId": wallet, "amountMinor": 100, "currency": "CNY", "credits": 100}
		case "/rpc/billing_native_topup_start":
			body = map[string]any{"orderId": order, "amountMinor": 100, "currency": "CNY",
				"client_action": map[string]any{"code_url": "weixin://wxpay/bizpayurl/test"}}
		default:
			t.Errorf("unexpected route %s", r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
			return
		}
		_ = json.NewEncoder(w).Encode(body)
	}))
	defer server.Close()
	authURL, rwURL, roURL, billingRWURL, billingROURL = server.URL, server.URL, server.URL, server.URL, server.URL
	req := httptest.NewRequest(http.MethodPost, "/payment/v1/credits/topups",
		strings.NewReader(`{"wallet_id":"`+wallet+`","amount_minor":100,"currency":"CNY","connector":"wechatpay"}`))
	req.Header.Set("Authorization", "Bearer user-token")
	req.Header.Set("Idempotency-Key", "billing-test-idempotency")
	w := httptest.NewRecorder()
	registryHTTPHandler(w, req)
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "weixin://wxpay/bizpayurl/test") {
		t.Fatalf("status=%d body=%s", w.Code, w.Body.String())
	}
	if strings.Join(calls, ",") != "/v2/me,/rpc/billing_wallet_get,/rpc/billing_topup_prepare,/rpc/billing_native_topup_start" {
		t.Fatalf("unexpected calls: %v", calls)
	}
}

func TestBillingTopupRejectsOrganizationMember(t *testing.T) {
	t.Setenv("BILLING_CREDITS_ENABLED", "true")
	oldAuth, oldRW, oldRO, oldSecret, oldBillingRW, oldBillingRO, oldBillingSecret := authURL, rwURL, roURL, jwtSecret, billingRWURL, billingROURL, billingSecret
	defer func() {
		authURL, rwURL, roURL, jwtSecret, billingRWURL, billingROURL, billingSecret = oldAuth, oldRW, oldRO, oldSecret, oldBillingRW, oldBillingRO, oldBillingSecret
	}()
	jwtSecret, billingSecret = "billing-test-secret", "billing-test-secret"
	const actor = "00000000-0000-0000-0000-000000000001"
	const wallet = "22222222-2222-4222-8222-222222222222"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v2/me":
			_, _ = w.Write([]byte(`{"identity":{"subject":"` + actor + `","issuer":"gotrue","organizations":[{"tenantRef":"org-test","role":"member"}]}}`))
		case "/rpc/billing_wallet_get":
			_, _ = w.Write([]byte(`{"id":"` + wallet + `","ownerKind":"organization","ownerRef":"org-test"}`))
		default:
			t.Errorf("unauthorized topup reached %s", r.URL.Path)
			w.WriteHeader(http.StatusForbidden)
		}
	}))
	defer server.Close()
	authURL, rwURL, roURL, billingRWURL, billingROURL = server.URL, server.URL, server.URL, server.URL, server.URL
	req := httptest.NewRequest(http.MethodPost, "/payment/v1/credits/topups",
		strings.NewReader(`{"wallet_id":"`+wallet+`","amount_minor":100,"currency":"CNY","connector":"wechatpay"}`))
	req.Header.Set("Authorization", "Bearer user-token")
	req.Header.Set("Idempotency-Key", "billing-test-idempotency")
	w := httptest.NewRecorder()
	registryHTTPHandler(w, req)
	if w.Code != http.StatusForbidden {
		t.Fatalf("status=%d body=%s", w.Code, w.Body.String())
	}
}

func TestBillingServiceTenantsExcludeBillingRole(t *testing.T) {
	id := identity{Groups: []string{"tenant:alpha:owner", "tenant:beta:admin", "tenant:gamma:billing", "tenant:delta:member"}}
	if got := strings.Join(billingServiceTenants(id), ","); got != "alpha,beta" {
		t.Fatalf("unexpected service manager tenants: %s", got)
	}
}

func TestBillingServiceRegisterUsesOwnerScope(t *testing.T) {
	t.Setenv("BILLING_CREDITS_ENABLED", "true")
	oldAuth, oldRW, oldRO, oldSecret, oldBillingRW, oldBillingRO, oldBillingSecret := authURL, rwURL, roURL, jwtSecret, billingRWURL, billingROURL, billingSecret
	defer func() {
		authURL, rwURL, roURL, jwtSecret, billingRWURL, billingROURL, billingSecret = oldAuth, oldRW, oldRO, oldSecret, oldBillingRW, oldBillingRO, oldBillingSecret
	}()
	jwtSecret, billingSecret = "billing-test-secret", "billing-test-secret"
	const actor = "00000000-0000-0000-0000-000000000001"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v2/me":
			_, _ = w.Write([]byte(`{"identity":{"subject":"` + actor + `","issuer":"gotrue","organizations":[{"tenantRef":"org-test","role":"owner"}]}}`))
		case "/rpc/billing_service_register":
			var body map[string]any
			if json.NewDecoder(r.Body).Decode(&body) != nil {
				t.Fatal("invalid RPC body")
			}
			tenants, ok := body["p_manage_tenants"].([]any)
			if !ok || len(tenants) != 1 || tenants[0] != "org-test" {
				t.Fatalf("unexpected manager scope: %#v", body["p_manage_tenants"])
			}
			_, _ = w.Write([]byte(`{"service_ref":"org-test/example","owner_tenant_ref":"org-test"}`))
		default:
			t.Errorf("unexpected route %s", r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer server.Close()
	authURL, rwURL, roURL, billingRWURL, billingROURL = server.URL, server.URL, server.URL, server.URL, server.URL
	req := httptest.NewRequest(http.MethodPost, "/payment/v1/credits/services", strings.NewReader(
		`{"owner_tenant_ref":"org-test","service_ref":"org-test/example","name":"Example","description":"","endpoint_ref":"service:example","pricing_mode":"fixed_and_metered"}`))
	req.Header.Set("Authorization", "Bearer user-token")
	w := httptest.NewRecorder()
	registryHTTPHandler(w, req)
	if w.Code != http.StatusCreated || !strings.Contains(w.Body.String(), "org-test/example") {
		t.Fatalf("status=%d body=%s", w.Code, w.Body.String())
	}
}

func TestBillingServicePriceRejectsEmptyPrice(t *testing.T) {
	t.Setenv("BILLING_CREDITS_ENABLED", "true")
	oldAuth := authURL
	defer func() { authURL = oldAuth }()
	const actor = "00000000-0000-0000-0000-000000000001"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v2/me" {
			t.Fatalf("invalid price reached RPC: %s", r.URL.Path)
		}
		_, _ = w.Write([]byte(`{"identity":{"subject":"` + actor + `","issuer":"gotrue","organizations":[{"tenantRef":"org-test","role":"owner"}]}}`))
	}))
	defer server.Close()
	authURL = server.URL
	req := httptest.NewRequest(http.MethodPost, "/payment/v1/credits/service-prices",
		strings.NewReader(`{"service_ref":"org-test/example","source_ref":"user-hub-save"}`))
	req.Header.Set("Authorization", "Bearer user-token")
	w := httptest.NewRecorder()
	registryHTTPHandler(w, req)
	if w.Code != http.StatusBadRequest {
		t.Fatalf("status=%d body=%s", w.Code, w.Body.String())
	}
}

func TestBillingServiceQuoteRequiresAndForwardsIdempotencyKey(t *testing.T) {
	t.Setenv("BILLING_CREDITS_ENABLED", "true")
	oldAuth, oldRW, oldRO, oldSecret, oldBillingRW, oldBillingRO, oldBillingSecret := authURL, rwURL, roURL, jwtSecret, billingRWURL, billingROURL, billingSecret
	defer func() {
		authURL, rwURL, roURL, jwtSecret, billingRWURL, billingROURL, billingSecret = oldAuth, oldRW, oldRO, oldSecret, oldBillingRW, oldBillingRO, oldBillingSecret
	}()
	jwtSecret, billingSecret = "billing-test-secret", "billing-test-secret"
	const actor = "00000000-0000-0000-0000-000000000001"
	rpcCalls := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v2/me":
			_, _ = w.Write([]byte(`{"identity":{"subject":"` + actor + `","issuer":"gotrue","organizations":[{"tenantRef":"org-test","role":"owner"}]}}`))
		case "/rpc/billing_service_quote_reserve_idempotent":
			rpcCalls++
			var body map[string]any
			if json.NewDecoder(r.Body).Decode(&body) != nil || body["p_idempotency_key"] != "quote-test-key" {
				t.Errorf("quote idempotency key was not forwarded: %#v", body)
			}
			_, _ = w.Write([]byte(`{"id":"00000000-0000-0000-0000-000000000002"}`))
		default:
			t.Errorf("unexpected route %s", r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer server.Close()
	authURL, rwURL, roURL, billingRWURL, billingROURL = server.URL, server.URL, server.URL, server.URL, server.URL
	body := `{"wallet_id":"00000000-0000-0000-0000-000000000003","service_ref":"org-test/example","scope_hash":"` + strings.Repeat("a", 64) + `","expires_at":"2026-10-15T08:00:00Z"}`
	for _, tc := range []struct {
		key    string
		status int
	}{{"", http.StatusBadRequest}, {"quote-test-key", http.StatusCreated}} {
		req := httptest.NewRequest(http.MethodPost, "/payment/v1/credits/service-quotes", strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer user-token")
		if tc.key != "" {
			req.Header.Set("Idempotency-Key", tc.key)
		}
		w := httptest.NewRecorder()
		registryHTTPHandler(w, req)
		if w.Code != tc.status {
			t.Fatalf("key=%q status=%d body=%s", tc.key, w.Code, w.Body.String())
		}
	}
	if rpcCalls != 1 {
		t.Fatalf("expected one reserve RPC, got %d", rpcCalls)
	}
}

func TestDatabaseRPCRetriesSerializationFailure(t *testing.T) {
	oldSecret, oldTenant := jwtSecret, tenantID
	defer func() { jwtSecret, tenantID = oldSecret, oldTenant }()
	jwtSecret, tenantID = "billing-test-secret", "re8ch"
	attempts := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		attempts++
		if attempts < 3 {
			w.WriteHeader(http.StatusConflict)
			_, _ = w.Write([]byte(`{"code":"40001","message":"serialization failure"}`))
			return
		}
		_, _ = w.Write([]byte(`{"ok":true}`))
	}))
	defer server.Close()
	out, err := rpc(server.URL, "serializable_test", map[string]any{"p_value": "same-idempotency-key"})
	if err != nil || out["ok"] != true || attempts != 3 {
		t.Fatalf("out=%v err=%v attempts=%d", out, err, attempts)
	}
}

func TestBillingUsageIngestionRequiresInternalToken(t *testing.T) {
	t.Setenv("BILLING_CREDITS_ENABLED", "true")
	t.Setenv("BILLING_USAGE_TOKEN", "usage-test-token")
	oldBillingRW, oldBillingSecret := billingRWURL, billingSecret
	defer func() { billingRWURL, billingSecret = oldBillingRW, oldBillingSecret }()
	billingSecret = "billing-test-secret"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/rpc/billing_usage_record" {
			t.Fatalf("unexpected RPC: %s", r.URL.Path)
		}
		var body map[string]any
		if json.NewDecoder(r.Body).Decode(&body) != nil || body["p_quantity"] != "1.25" {
			t.Fatalf("unexpected usage body: %#v", body)
		}
		_, _ = w.Write([]byte(`{"event_id":"gateway-hour-1"}`))
	}))
	defer server.Close()
	billingRWURL = server.URL
	body := `{"event_id":"gateway-hour-1","service_ref":"platform/compute.workload.v1",` +
		`"wallet_id":"22222222-2222-4222-8222-222222222222","meter_code":"cpu_core_hour",` +
		`"quantity":"1.25","period_start":"2026-10-13T01:00:00Z","period_end":"2026-10-13T02:00:00Z",` +
		`"evidence_sha256":"` + strings.Repeat("a", 64) + `","source_kind":"platform_gateway"}`

	unauthorized := httptest.NewRequest(http.MethodPost, "/payment/v1/internal/credits/usage-events", strings.NewReader(body))
	unauthorizedWriter := httptest.NewRecorder()
	registryHTTPHandler(unauthorizedWriter, unauthorized)
	if unauthorizedWriter.Code != http.StatusUnauthorized {
		t.Fatalf("unauthorized status=%d", unauthorizedWriter.Code)
	}

	req := httptest.NewRequest(http.MethodPost, "/payment/v1/internal/credits/usage-events", strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer usage-test-token")
	w := httptest.NewRecorder()
	registryHTTPHandler(w, req)
	if w.Code != http.StatusAccepted || !strings.Contains(w.Body.String(), "gateway-hour-1") {
		t.Fatalf("status=%d body=%s", w.Code, w.Body.String())
	}
}

func TestBillingUsageIngestionAcceptsBifurcateEnvelope(t *testing.T) {
	t.Setenv("BILLING_USAGE_TOKEN", "usage-test-token")
	oldBillingRW, oldBillingSecret := billingRWURL, billingSecret
	defer func() { billingRWURL, billingSecret = oldBillingRW, oldBillingSecret }()
	billingSecret = "billing-test-secret"
	var calls int
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls++
		var body map[string]any
		_ = json.NewDecoder(r.Body).Decode(&body)
		switch r.URL.Path {
		case "/rpc/billing_wallet_ensure":
			if body["p_owner_kind"] != "organization" || body["p_owner_ref"] != "admin" {
				t.Fatalf("unexpected wallet body: %#v", body)
			}
			_, _ = w.Write([]byte(`{"id":"22222222-2222-4222-8222-222222222222"}`))
		case "/rpc/billing_usage_record":
			if body["p_service_ref"] != "platform/application.ledger.v1" ||
				body["p_meter_code"] != "instance_runtime" || body["p_quantity"] != "60" {
				t.Fatalf("unexpected usage body: %#v", body)
			}
			_, _ = w.Write([]byte(`{"event_id":"ledger-runtime-1"}`))
		default:
			t.Fatalf("unexpected RPC: %s", r.URL.Path)
		}
	}))
	defer server.Close()
	billingRWURL = server.URL
	body := `{"event":{"eventId":"ledger-runtime-1","tenantRef":"admin","quantity":60,` +
		`"periodStart":"2026-11-09T01:00:00Z","periodEnd":"2026-11-09T01:01:00Z"},` +
		`"service_ref":"platform/application.ledger.v1","meter_code":"instance_runtime"}`
	req := httptest.NewRequest(http.MethodPost, "/payment/v1/internal/credits/usage-events", strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer usage-test-token")
	w := httptest.NewRecorder()
	registryHTTPHandler(w, req)
	if w.Code != http.StatusAccepted || calls != 2 {
		t.Fatalf("status=%d calls=%d body=%s", w.Code, calls, w.Body.String())
	}
}

func TestSettleUsageOnceUsesClosedHour(t *testing.T) {
	oldBillingRW, oldBillingSecret := billingRWURL, billingSecret
	defer func() { billingRWURL, billingSecret = oldBillingRW, oldBillingSecret }()
	billingSecret = "billing-test-secret"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/rpc/billing_usage_settle_hour" {
			t.Fatalf("unexpected RPC: %s", r.URL.Path)
		}
		var body map[string]any
		_ = json.NewDecoder(r.Body).Decode(&body)
		if body["p_before"] != "2026-10-13T02:00:00Z" || body["p_limit"] != float64(500) {
			t.Fatalf("unexpected settlement body: %#v", body)
		}
		_, _ = w.Write([]byte(`{"settled":1,"rejected":0}`))
	}))
	defer server.Close()
	billingRWURL = server.URL
	before, _ := time.Parse(time.RFC3339, "2026-10-13T02:00:00Z")
	out, err := settleUsageOnce(before, 500)
	if err != nil || out["settled"] != float64(1) {
		t.Fatalf("out=%v err=%v", out, err)
	}
}

func TestServiceQuoteSettlementIsInternalOnly(t *testing.T) {
	t.Setenv("BILLING_CREDITS_ENABLED", "true")
	t.Setenv("BILLING_USAGE_TOKEN", "usage-test-token")
	oldBillingRW, oldBillingSecret := billingRWURL, billingSecret
	defer func() { billingRWURL, billingSecret = oldBillingRW, oldBillingSecret }()
	billingSecret = "billing-test-secret"
	const quote = "33333333-3333-4333-8333-333333333333"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/rpc/billing_service_quote_finish_internal" {
			t.Fatalf("unexpected RPC: %s", r.URL.Path)
		}
		_, _ = w.Write([]byte(`{"id":"` + quote + `","status":"settled"}`))
	}))
	defer server.Close()
	billingRWURL = server.URL
	req := httptest.NewRequest(http.MethodPost,
		"/payment/v1/internal/credits/service-quotes/"+quote+"/settle", nil)
	req.Header.Set("Authorization", "Bearer usage-test-token")
	w := httptest.NewRecorder()
	registryHTTPHandler(w, req)
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), "settled") {
		t.Fatalf("status=%d body=%s", w.Code, w.Body.String())
	}
}
