package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestV2EmailHookRequiresVerifiedContactAndSignedPayload(t *testing.T) {
	oldSecret, oldRW, oldDelivery, oldJWT := identityEmailHookSecret, identityRWURL, emailDelivery, jwtSecret
	defer func() {
		identityEmailHookSecret, identityRWURL, emailDelivery, jwtSecret = oldSecret, oldRW, oldDelivery, oldJWT
	}()
	key := []byte(strings.Repeat("k", 32))
	identityEmailHookSecret = "v1,whsec_" + base64.StdEncoding.EncodeToString(key)
	emailDelivery = "smtp"
	jwtSecret = "test-only-identity-jwt-secret"
	mailer := &fakeOTPMailer{}
	withOTPMailer(t, mailer)
	approved := true
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/rpc/email_hook_authorization" || !strings.HasPrefix(r.Header.Get("Authorization"), "Bearer ") {
			t.Errorf("invalid authority call: %s", r.URL.Path)
		}
		if approved {
			fmt.Fprint(w, "true")
		} else {
			fmt.Fprint(w, "false")
		}
	}))
	defer server.Close()
	identityRWURL = server.URL
	body := []byte(`{"user":{"id":"11111111-1111-1111-1111-111111111111","email":"harry@re8ch.com"},"email_data":{"email_action_type":"magiclink","token":"123456"}}`)
	timestamp := fmt.Sprint(time.Now().Unix())
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte("test." + timestamp + "."))
	mac.Write(body)
	event := &testEvent{method: "POST", path: "/auth/v2/send-email-hook", body: body, headers: map[string]string{
		"Webhook-Id": "test", "Webhook-Timestamp": timestamp, "Webhook-Signature": "v1," + base64.StdEncoding.EncodeToString(mac.Sum(nil)),
	}}
	if got := v2SendEmailHook(event); got.StatusCode != 200 || len(mailer.mails) != 1 {
		t.Fatalf("allowed hook: %d mails=%d", got.StatusCode, len(mailer.mails))
	}
	approved = false
	if got := v2SendEmailHook(event); got.StatusCode != 403 {
		t.Fatalf("denied hook: %d", got.StatusCode)
	}
	event.headers["Webhook-Signature"] = "v1,bad"
	if got := v2SendEmailHook(event); got.StatusCode != 401 {
		t.Fatalf("invalid signature: %d", got.StatusCode)
	}
}
