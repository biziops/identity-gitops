package pgrstjwt

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"strings"
	"time"
)

// Identity carries the shared RE8CH auth principal fields that product APIs
// project into short-lived PostgREST JWTs.
type Identity struct {
	Subject        string
	Issuer         string
	Email          string
	EmailVerified  bool
	Provider       string
	Groups         []string
	SessionID      string
	DeviceID       string
	FleetDeviceID  string
	DeviceTrust    string
	AuthMethods    []string
	AssuranceLevel string
}

type Claims struct {
	Role          string
	Service       string
	Issuer        string
	Audience      string
	TenantID      string
	ProductUserID string
	RequestID     string
	TTL           time.Duration
	Now           time.Time
	Identity      Identity
	Extra         map[string]any
}

func Sign(secret string, claims Claims) (string, error) {
	secret = strings.TrimSpace(secret)
	if secret == "" {
		return "", errors.New("missing PostgREST JWT secret")
	}
	if claims.Role == "" {
		return "", errors.New("missing PostgREST role")
	}
	now := claims.Now
	if now.IsZero() {
		now = time.Now()
	}
	ttl := claims.TTL
	if ttl <= 0 {
		ttl = 10 * time.Minute
	}
	payload := map[string]any{
		"role":    claims.Role,
		"service": claims.Service,
		"iss":     claims.Issuer,
		"iat":     now.Unix(),
		"exp":     now.Add(ttl).Unix(),
	}
	if claims.Audience != "" {
		payload["aud"] = claims.Audience
	}
	if claims.TenantID != "" {
		payload["tenant_id"] = claims.TenantID
	}
	if claims.ProductUserID != "" {
		payload["product_user_id"] = claims.ProductUserID
		payload["user_id"] = claims.ProductUserID
		payload["sub"] = claims.ProductUserID
	}
	if claims.RequestID != "" {
		payload["request_id"] = claims.RequestID
	}
	addIdentityClaims(payload, claims.Identity)
	for key, value := range claims.Extra {
		if strings.TrimSpace(key) != "" && value != nil {
			payload[key] = value
		}
	}
	header, _ := json.Marshal(map[string]any{"alg": "HS256", "typ": "JWT"})
	body, _ := json.Marshal(payload)
	input := b64(header) + "." + b64(body)
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(input))
	return input + "." + b64(mac.Sum(nil)), nil
}

func addIdentityClaims(payload map[string]any, id Identity) {
	if id.Subject != "" {
		payload["auth_subject"] = id.Subject
		payload["identity_subject"] = id.Subject
	}
	if id.Issuer != "" {
		payload["identity_issuer"] = id.Issuer
	}
	if id.Provider != "" {
		payload["identity_provider"] = id.Provider
	}
	if id.Email != "" {
		payload["email"] = id.Email
		payload["email_verified"] = id.EmailVerified
	}
	if len(id.Groups) > 0 {
		payload["groups"] = id.Groups
	}
	if id.SessionID != "" {
		payload["session_id"] = id.SessionID
	}
	if id.DeviceID != "" {
		payload["device_id"] = id.DeviceID
	}
	if id.FleetDeviceID != "" {
		payload["fleet_device_id"] = id.FleetDeviceID
	}
	if id.DeviceTrust != "" {
		payload["device_trust"] = id.DeviceTrust
	}
	if len(id.AuthMethods) > 0 {
		payload["amr"] = id.AuthMethods
	}
	if id.AssuranceLevel != "" {
		payload["acr"] = id.AssuranceLevel
	}
}

func b64(raw []byte) string { return base64.RawURLEncoding.EncodeToString(raw) }
