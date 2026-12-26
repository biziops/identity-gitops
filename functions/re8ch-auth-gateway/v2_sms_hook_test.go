package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"fmt"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"
)

type smsRoundTrip func(*http.Request) (*http.Response, error)

func (f smsRoundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestSendSMSHookVerifiesSignatureAndUsesTencent(t *testing.T) {
	oldSecret, oldClient := identitySMSHookSecret, httpClient
	defer func() { identitySMSHookSecret, httpClient = oldSecret, oldClient }()
	key := []byte(strings.Repeat("s", 32))
	identitySMSHookSecret = "v1,whsec_" + base64.StdEncoding.EncodeToString(key)
	t.Setenv("TENCENT_SECRET_ID", "test-id")
	t.Setenv("TENCENT_SECRET_KEY", "test-key")
	t.Setenv("TENCENT_SMS_SDK_APP_ID", "test-app")
	t.Setenv("TENCENT_SMS_SIGN_NAME", "RE8CH")
	t.Setenv("TENCENT_SMS_TEMPLATE_ID", "test-template")
	calls := 0
	httpClient = &http.Client{Transport: smsRoundTrip(func(r *http.Request) (*http.Response, error) {
		calls++
		if r.URL.Host != "sms.tencentcloudapi.com" || r.Header.Get("X-TC-Action") != "SendSms" ||
			!strings.Contains(r.Header.Get("Authorization"), "Credential=test-id/") {
			t.Errorf("unexpected Tencent request headers")
		}
		body, _ := io.ReadAll(r.Body)
		if !strings.Contains(string(body), `"+8613800000000"`) || !strings.Contains(string(body), `"123456"`) {
			t.Errorf("unexpected Tencent request body")
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(`{"Response":{"SendStatusSet":[{"Code":"Ok"}]}}`)), Header: make(http.Header)}, nil
	})}
	body := []byte(`{"user":{"phone":"+8613800000000"},"sms":{"otp":"123456"}}`)
	timestamp := fmt.Sprint(time.Now().Unix())
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte("sms." + timestamp + "."))
	mac.Write(body)
	event := &testEvent{method: "POST", body: body, headers: map[string]string{
		"Webhook-Id": "sms", "Webhook-Timestamp": timestamp,
		"Webhook-Signature": "v1," + base64.StdEncoding.EncodeToString(mac.Sum(nil)),
	}}
	if response := v2SendSMSHook(event); response.StatusCode != 200 || calls != 1 {
		t.Fatalf("signed SMS hook: status=%d calls=%d", response.StatusCode, calls)
	}
	event.headers["Webhook-Signature"] = "v1,invalid"
	if response := v2SendSMSHook(event); response.StatusCode != 401 || calls != 1 {
		t.Fatalf("unsigned SMS hook: status=%d calls=%d", response.StatusCode, calls)
	}
}
