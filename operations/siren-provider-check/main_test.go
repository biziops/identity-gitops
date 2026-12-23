package main

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"golang.org/x/crypto/nacl/box"
	"testing"
)

func TestSeal(t *testing.T) {
	pub, priv, err := box.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := seal("APP-test123", base64.StdEncoding.EncodeToString(pub[:]))
	if err != nil {
		t.Fatal(err)
	}
	var payload map[string]string
	if json.Unmarshal(raw, &payload) != nil || len(payload) != 2 {
		t.Fatal("unexpected fields")
	}
	b, _ := base64.StdEncoding.DecodeString(payload["encrypted_value"])
	msg, ok := box.OpenAnonymous(nil, b, pub, priv)
	if !ok || string(msg) != "APP-test123" {
		t.Fatal("broken binding")
	}
	if _, err := seal("access-token", environmentKey); err == nil {
		t.Fatal("accepted non-app value")
	}
}
func TestMonthlyUSD(t *testing.T) {
	for _, v := range []string{"9", "9.0", "9.00"} {
		if !monthlyUSD.MatchString(v) {
			t.Fatal(v)
		}
	}
	for _, v := range []string{"", "9.01", "9.001", "9e0", "+9", "10", "90", "9x00"} {
		if monthlyUSD.MatchString(v) {
			t.Fatal(v)
		}
	}
}
