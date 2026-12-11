package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestCreditDispatchPostsVerifiedPaymentAndAcknowledges(t *testing.T) {
	oldRW, oldCredits, oldPaymentSecret, oldCreditsSecret, oldScope := rwURL, creditsRWURL, jwtSecret, creditsJWTSecret, merchantScope
	defer func() {
		rwURL, creditsRWURL, jwtSecret, creditsJWTSecret, merchantScope = oldRW, oldCredits, oldPaymentSecret, oldCreditsSecret, oldScope
	}()
	jwtSecret, creditsJWTSecret, merchantScope = "test-payment-secret", "test-identity-secret", "re8ch"
	posted, acked := false, false
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") == "" {
			t.Error("missing service credential")
		}
		switch r.URL.Path {
		case "/rpc/credit_outbox_claim":
			_ = json.NewEncoder(w).Encode(map[string]any{"id": 1, "eventId": "44444444-4444-4444-8444-444444444444",
				"eventType": "payment.succeeded", "businessReference": "credits:33333333-3333-4333-8333-333333333333",
				"paymentId": "22222222-2222-4222-8222-222222222222", "payerSubject": "re8ch:user:11111111-1111-4111-8111-111111111111",
				"merchantScope": "re8ch", "amountMinor": 100, "currency": "CNY"})
		case "/rpc/credits_topup_post":
			posted = true
			var body map[string]any
			_ = json.NewDecoder(r.Body).Decode(&body)
			if body["p_amount_minor"] != float64(100) || body["p_payer"] != "11111111-1111-4111-8111-111111111111" {
				t.Errorf("wrong credit post: %v", body)
			}
			_, _ = w.Write([]byte(`{"transactionId":"test"}`))
		case "/rpc/credit_outbox_ack":
			if !posted {
				t.Error("ack before posting")
			}
			acked = true
			_, _ = w.Write([]byte(`{"acked":true}`))
		default:
			t.Errorf("unexpected path %s", r.URL.Path)
			w.WriteHeader(404)
		}
	}))
	defer server.Close()
	rwURL, creditsRWURL = server.URL, server.URL
	if err := dispatchCreditEvent(); err != nil {
		t.Fatal(err)
	}
	if !posted || !acked {
		t.Fatalf("posted=%v acked=%v", posted, acked)
	}
}
