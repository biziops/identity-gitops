package wechatpayx

import (
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestJSAPIOrderAndMiniPaymentSignature(t *testing.T) {
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	private := string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: mustPKCS8(t, key)}))
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "POST" || r.URL.Path != "/v3/pay/transactions/jsapi" || r.Header.Get("Authorization") == "" {
			t.Errorf("invalid JSAPI request: %s %s", r.Method, r.URL.Path)
		}
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Error(err)
		}
		payer, _ := body["payer"].(map[string]any)
		if body["appid"] != "wx-test" || payer["openid"] != "openid-test" {
			t.Errorf("wrong payer: %#v", body)
		}
		_, _ = w.Write([]byte(`{"prepay_id":"wxprepay123456789"}`))
	}))
	defer server.Close()
	config := Config{Enabled: true, MchID: "merchant", AppID: "wx-test", SerialNo: "serial", PrivateKey: private, APIV3Key: "01234567890123456789012345678901", Gateway: server.URL, NotifyURL: "https://example.com/notify"}
	result, err := CreateJSAPIOrder(server.Client(), config, JSAPIOrderRequest{OutTradeNo: "RC123", Description: "Credits", AmountFen: 100, OpenID: "openid-test", ExpiresAt: time.Now().Add(10 * time.Minute)})
	if err != nil || result.PrepayID != "wxprepay123456789" {
		t.Fatalf("order=%#v err=%v", result, err)
	}
	params, err := SignMiniPayment(config, result.PrepayID)
	if err != nil {
		t.Fatal(err)
	}
	if params.SignType != "RSA" || params.Package != "prepay_id=wxprepay123456789" {
		t.Fatalf("params=%#v", params)
	}
	signature, err := base64.StdEncoding.DecodeString(params.PaySign)
	if err != nil {
		t.Fatal(err)
	}
	digest := sha256.Sum256([]byte(config.AppID + "\n" + params.TimeStamp + "\n" + params.NonceStr + "\n" + params.Package + "\n"))
	if err := rsa.VerifyPKCS1v15(&key.PublicKey, crypto.SHA256, digest[:], signature); err != nil {
		t.Fatalf("invalid mini-program signature: %v", err)
	}
}
func mustPKCS8(t *testing.T, key *rsa.PrivateKey) []byte {
	t.Helper()
	value, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	return value
}
