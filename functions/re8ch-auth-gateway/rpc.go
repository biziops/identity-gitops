package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"sync"
	"time"

	"re8ch/pkg/mgrrpc"
)

const (
	routeRO = "ro"
	routeRW = "rw"
)

type mgrAuthRPC struct{ client *mgrrpc.Client }

var rpcBackend rpcCaller
var rpcBackendMu sync.Mutex

func (m mgrAuthRPC) Call(route string, name string, payload map[string]any, auth string) (any, error) {
	r := mgrrpc.RouteRW
	if route == routeRO {
		r = mgrrpc.RouteRO
	}
	return m.client.CallRoute(r, name, payload, auth)
}

func rpc() rpcCaller {
	rpcBackendMu.Lock()
	defer rpcBackendMu.Unlock()
	if rpcBackend == nil {
		// The legacy RPC resolver must never replace the shared identity client
		// transport: public DNS cannot resolve Kubernetes service names.
		client := *httpClient
		rpcBackend = mgrAuthRPC{client: mgrrpc.NewFromEnv(&client)}
	}
	return rpcBackend
}

func serviceAuth() string {
	if jwtSecret == "" {
		return ""
	}
	now := time.Now().Unix()
	header, _ := json.Marshal(map[string]any{"alg": "HS256", "typ": "JWT"})
	payload, _ := json.Marshal(map[string]any{
		"role":    serviceRole,
		"service": true,
		"iss":     apiBaseURL,
		"aud":     mgrrpc.AudienceFromEnv(),
		"iat":     now,
		"exp":     now + 3600,
	})
	input := base64.RawURLEncoding.EncodeToString(header) + "." + base64.RawURLEncoding.EncodeToString(payload)
	mac := hmac.New(sha256.New, []byte(jwtSecret))
	mac.Write([]byte(input))
	return "Bearer " + input + "." + base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

func rpcMap(route, name string, payload map[string]any) (map[string]any, error) {
	raw, err := rpc().Call(route, name, payload, serviceAuth())
	if err != nil {
		return nil, err
	}
	return asMap(raw), nil
}

func newSessionEnvelope() sessionEnvelope {
	token := randomToken(32)
	return sessionEnvelope{Token: token, TokenHash: sha256Hex(token), ExpiresAt: time.Now().Add(sessionTTL)}
}

func identityFromMap(raw map[string]any) (identity, error) {
	source := raw
	if nested := asMap(raw["identity"]); len(nested) > 0 {
		source = nested
	}
	if asString(source["subject"]) == "" {
		return identity{}, errors.New("identity missing subject")
	}
	return identity{
		Subject:        asString(source["subject"]),
		Issuer:         asString(source["issuer"]),
		Email:          asString(source["email"]),
		EmailVerified:  asBool(source["emailVerified"]),
		Phone:          asString(source["phone"]),
		Name:           asString(source["name"]),
		AvatarURL:      asString(source["avatarUrl"]),
		Provider:       asString(source["provider"]),
		Groups:         stringArray(source["groups"]),
		Organizations:  organizationsFrom(source["organizations"]),
		SessionID:      asString(source["sessionId"]),
		DeviceID:       asString(source["deviceId"]),
		FleetDeviceID:  asString(source["fleetDeviceId"]),
		DeviceTrust:    asString(source["deviceTrust"]),
		AuthMethods:    stringArray(source["amr"]),
		AssuranceLevel: asString(source["acr"]),
		ExpiresAt:      timeFromAny(source["expiresAt"]),
	}, nil
}

func organizationsFrom(raw any) []organization {
	items := asArray(raw)
	result := make([]organization, 0, len(items))
	for _, item := range items {
		value := asMap(item)
		if tenantRef := asString(value["tenantRef"]); tenantRef != "" {
			result = append(result, organization{TenantRef: tenantRef, DisplayName: asString(value["displayName"]), Role: asString(value["role"])})
		}
	}
	return result
}

func timeFromAny(raw any) time.Time {
	switch typed := raw.(type) {
	case time.Time:
		return typed
	case string:
		t, _ := time.Parse(time.RFC3339, typed)
		return t
	default:
		return time.Time{}
	}
}

func verifySessionToken(token string) (identity, map[string]any, error) {
	if token == "" {
		return identity{}, nil, errors.New("missing session")
	}
	out, err := rpcMap(routeRO, "auth_session_verify", map[string]any{"p_token_hash": sha256Hex(token)})
	if err != nil {
		return identity{}, nil, err
	}
	if !asBool(out["authenticated"]) {
		return identity{}, out, errors.New("session inactive")
	}
	id, err := identityFromMap(out)
	return id, out, err
}
