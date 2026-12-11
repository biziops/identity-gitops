package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestAuthenticateRequiresCanonicalGoTrueSubject(t *testing.T) {
	subject := "46c34c5f-3efe-4a04-8c26-67b0737da1c1"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/auth/v2/me" || r.Header.Get("Authorization") != "Bearer session" {
			t.Errorf("unexpected auth request: %s", r.URL.Path)
		}
		_, _ = w.Write([]byte(`{"identity":{"subject":"` + subject + `","groups":["re8ch:pricing-admins"]}}`))
	}))
	defer server.Close()
	t.Setenv("RE8CH_AUTH_BASE_URL", server.URL+"/auth")
	id, err := authenticateHeaders("Bearer session", "")
	if err != nil || id.Subject != subject {
		t.Fatalf("identity=%#v err=%v", id, err)
	}
}

func TestActiveTenantRequiresMatchingActiveMembership(t *testing.T) {
	subject := "46c34c5f-3efe-4a04-8c26-67b0737da1c1"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/auth/v2/catalog-context" || r.Header.Get("Authorization") != "Bearer session" {
			t.Fatalf("unexpected context request: %s", r.URL.Path)
		}
		_, _ = w.Write([]byte(`{"userId":"` + subject + `","activeTenantRef":"re8ch","memberships":[{"tenantRef":"re8ch","status":"active"}]}`))
	}))
	defer server.Close()
	t.Setenv("RE8CH_AUTH_BASE_URL", server.URL+"/auth")
	tenant, err := activeTenantHeaders("Bearer session", "", subject)
	if err != nil || tenant != "re8ch" {
		t.Fatalf("tenant=%q err=%v", tenant, err)
	}
}

func TestPaymentAdminGroupIsSeparateFromPricing(t *testing.T) {
	pricing := identity{Groups: []string{"re8ch:pricing-admins"}}
	payments := identity{Groups: []string{"re8ch:payments-admins"}}
	if memberOf(pricing, "re8ch:payments-admins") {
		t.Fatal("pricing administrator received payment-channel authority")
	}
	if !memberOf(payments, "re8ch:payments-admins") {
		t.Fatal("payment administrator group was not recognized")
	}
}

func TestPaymentChannelPolicyUsesRWPostgREST(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/rpc/payment_channel_get" || r.Method != http.MethodPost {
			t.Fatalf("unexpected channel request: %s %s", r.Method, r.URL.Path)
		}
		if r.Header.Get("Content-Profile") != "commerce_api" || r.Header.Get("Authorization") == "" {
			t.Fatal("channel request did not use authenticated commerce PostgREST")
		}
		var body map[string]any
		if json.NewDecoder(r.Body).Decode(&body) != nil || body["p_channel"] != "native" {
			t.Fatalf("unexpected body: %#v", body)
		}
		_, _ = w.Write([]byte(`{"channel":"native","enabled":true,"version":1}`))
	}))
	defer server.Close()
	t.Setenv("COMMERCE_RW_URL", server.URL)
	t.Setenv("COMMERCE_JWT_SECRET", "test-secret")
	t.Setenv("COMMERCE_PAYMENT_EMERGENCY_DISABLED", "false")
	enabled, err := paymentChannelEnabled("native")
	if err != nil || !enabled {
		t.Fatalf("enabled=%v err=%v", enabled, err)
	}
}

func TestEmergencyBrakeOverridesDatabasePolicy(t *testing.T) {
	t.Setenv("COMMERCE_PAYMENT_EMERGENCY_DISABLED", "true")
	enabled, err := paymentChannelEnabled("native")
	if err != nil || enabled {
		t.Fatalf("enabled=%v err=%v", enabled, err)
	}
}

func TestAuthenticateRejectsLegacySubject(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"identity":{"subject":"re8ch:user:123"}}`))
	}))
	defer server.Close()
	t.Setenv("RE8CH_AUTH_BASE_URL", server.URL)
	if _, err := authenticateHeaders("Bearer session", ""); err == nil {
		t.Fatal("legacy subject accepted")
	}
}

func TestMiniPaymentUsesMiniAppIDAndAcceptsBothConfiguredAppIDs(t *testing.T) {
	t.Setenv("WX_PAY_APP_ID", "wx-web")
	t.Setenv("WECHAT_MINI_APP_ID", "wx-mini")
	if got := wechatConfig().AppID; got != "wx-web" {
		t.Fatalf("web AppID = %q", got)
	}
	if got := wechatMiniConfig().AppID; got != "wx-mini" {
		t.Fatalf("mini AppID = %q", got)
	}
	for _, appID := range []string{"wx-web", "wx-mini"} {
		if !configuredPayAppID(appID) {
			t.Fatalf("configured AppID %q rejected", appID)
		}
	}
	for _, appID := range []string{"", "wx-other"} {
		if configuredPayAppID(appID) {
			t.Fatalf("unconfigured AppID %q accepted", appID)
		}
	}
}
