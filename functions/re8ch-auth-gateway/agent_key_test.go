package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"testing"
)

func TestAgentDeviceProof(t *testing.T) {
	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	enc := base64.RawURLEncoding.EncodeToString
	p := deviceProof{Challenge: "userhub:centurion:re8ch:v1:fixture"}
	p.Signature = enc(ed25519.Sign(priv, []byte(p.Challenge)))
	if !deviceVerify(p, enc(pub)) || deviceVerify(p, "invalid") {
		t.Fatal("verification mismatch")
	}
	p.Challenge += "changed"
	if deviceVerify(p, enc(pub)) {
		t.Fatal("accepted altered challenge")
	}
}
