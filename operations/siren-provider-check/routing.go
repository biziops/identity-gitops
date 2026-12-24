package main

import (
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"os"
	"regexp"
)

// Pinned recipient of non-credential routing identifiers for the one-time
// pg-billing migration. No caller-supplied destination or payload fields.
const routingRecipient = `-----BEGIN PUBLIC KEY-----
MIICIjANBgkqhkiG9w0BAQEFAAOCAg8AMIICCgKCAgEAx6QoJlt3SYvEfPq+QNTV
BPvbK6eOJ/2XCm/UnTeYX05ni6uNr9t7w808iIf5ijY4tMFcAC5VKOLhfyuqoQ41
VDJd0uktN3k/JGsCMQ+bxTl6emQJkvhdckDUamqJz7clgHIcplMN9f5bryiVtJSI
P+mXqss7pIV2DegujB8Yj7bXKQBMU8zHv6UddKgCEdvWykXwcodWvobQBTtMmOXI
4pKd7He6P/2q8QlxsF+jFIUkFgHNga7mJIl06/H2tNEI/nLGT7Jo90hR4bkc4znS
ksHUKCZHHeKjZZVbTFo7iKOc/vfMShUlh60MWUDUnoSL9BSq6fkr+8BelczBHNWk
cHhYlynmRX6G5ANjaT9m2pSrK/XpNZyhpOR/ZVzJvsUMLa9u9f1uYDKqDWGGlDvl
26dmg7Wu+5tBgwJJALoUkTjiIY5zrBc3ZEEAAVz/z/SW6cNvN/bt7kuTzuUuJLNv
7AqsBplxVvwz1PFAtmWAubYlU5pHHtl9EtQFnGUweZlvRUDmDZwrxrMlqj+6lXNU
zlKXiTgwkQWFrXPvz5PC470sTDK0r2/mR6aEMEDG4WJQUc7GlaVKY3Z+H9HK744j
CKVvhKAH7MGwZ9anfGiE/T0CW8pJg0A3xSw8n7mbIZA5oY1/ZtQO60cGB7B7QxvN
BZ5svvf/ml+qydV4/zNngmMCAwEAAQ==
-----END PUBLIC KEY-----
`
const routingContext = "re8ch/siren/paypal-routing/v1"

type routingIDs struct {
	Merchant     string `json:"merchant"`
	App          string `json:"app"`
	Subscription string `json:"subscription"`
	Usage        string `json:"usage"`
}

func sealRouting(ids routingIDs) ([]byte, error) {
	invalid := errors.New("unverified payment routing")
	if !regexp.MustCompile("^[2-9A-HJ-NP-Z]{13}$").MatchString(ids.Merchant) ||
		!regexp.MustCompile("^APP-[A-Za-z0-9-]{5,90}$").MatchString(ids.App) ||
		!hookID.MatchString(ids.Subscription) || !hookID.MatchString(ids.Usage) || ids.Usage == ids.Subscription {
		return nil, invalid
	}
	block, rest := pem.Decode([]byte(routingRecipient))
	if block == nil || block.Type != "PUBLIC KEY" || len(rest) != 0 {
		return nil, invalid
	}
	pk, err := x509.ParsePKIXPublicKey(block.Bytes)
	if err != nil {
		return nil, invalid
	}
	pub, ok := pk.(*rsa.PublicKey)
	if !ok || pub.N.BitLen() < 3072 {
		return nil, invalid
	}
	plain, err := json.Marshal(ids)
	if err != nil {
		return nil, invalid
	}
	cipher, err := rsa.EncryptOAEP(sha256.New(), rand.Reader, pub, plain, []byte(routingContext))
	if err != nil {
		return nil, invalid
	}
	return []byte(base64.StdEncoding.EncodeToString(cipher)), nil
}
func deliverRouting(routes map[string]string) bool {
	if os.Getenv("REGISTER_MISSING") == "true" {
		return false
	}
	data, err := sealRouting(routingIDs{os.Getenv("PP_MERCHANT"), os.Getenv("PP_APP"), routes["paypal_webhook_id"], routes["paypal_usage_webhook_id"]})
	return err == nil && os.WriteFile("routing.oaep", data, 0600) == nil
}
