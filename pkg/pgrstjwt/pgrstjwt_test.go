package pgrstjwt

import (
	"encoding/base64"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestSignIncludesStandardIdentityClaims(t *testing.T) {
	token, err := Sign("secret", Claims{
		Role:          "compocv_pgrst",
		Service:       "compocv",
		Issuer:        "https://api.re8ch.com/compocv",
		Audience:      "https://db-rw.re8ch.com/compocv",
		TenantID:      "compocv",
		ProductUserID: "42",
		RequestID:     "req-1",
		Now:           time.Unix(1000, 0),
		TTL:           time.Minute,
		Identity: Identity{
			Subject:        "re8ch:user:7",
			Issuer:         "https://api.re8ch.com/auth",
			Provider:       "authentik",
			Email:          "user@example.com",
			EmailVerified:  true,
			Groups:         []string{"re8ch:operators"},
			SessionID:      "11",
			DeviceID:       "12",
			FleetDeviceID:  "fleet-host-1",
			DeviceTrust:    "managed",
			AuthMethods:    []string{"webauthn"},
			AssuranceLevel: "urn:re8ch:loa:2",
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		t.Fatalf("token parts = %d", len(parts))
	}
	raw, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		t.Fatal(err)
	}
	var claims map[string]any
	if err := json.Unmarshal(raw, &claims); err != nil {
		t.Fatal(err)
	}
	for key, want := range map[string]string{
		"role":              "compocv_pgrst",
		"service":           "compocv",
		"tenant_id":         "compocv",
		"product_user_id":   "42",
		"user_id":           "42",
		"auth_subject":      "re8ch:user:7",
		"identity_issuer":   "https://api.re8ch.com/auth",
		"identity_provider": "authentik",
		"session_id":        "11",
		"fleet_device_id":   "fleet-host-1",
		"device_trust":      "managed",
		"acr":               "urn:re8ch:loa:2",
		"request_id":        "req-1",
	} {
		if got := claims[key]; got != want {
			t.Fatalf("%s = %#v, want %q", key, got, want)
		}
	}
}
