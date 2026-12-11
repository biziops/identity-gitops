package main

import (
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"log"
	"math/big"
	"net/http"
	"net/url"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

// auth.re8ch.com is the broker issuer consumed by Stalwart. Stalwart is the
// public issuer consumed by Kubernetes and ConnecTool, so Dex is no longer in
// the authentication chain.
func upstreamIssuer() string { return env("AUTH_OIDC_ISSUER", "https://auth.re8ch.com") }

func upstreamClient() (string, string, string) {
	return env("AUTH_OIDC_CLIENT_ID", ""), env("AUTH_OIDC_CLIENT_SECRET", ""), env("AUTH_OIDC_REDIRECT_URI", "")
}

const cloudDiskClientID = "re8ch-cloud-disk-web"
const cloudDiskRedirectURI = "https://cloud-disk.service.re8ch.com/oauth2/callback"
const litellmClientID = "litellm"
const litellmRedirectURI = "https://litellm.service.re8ch.com/sso/callback"
const cubeSandboxClientID = "cube-sandbox"
const cubeSandboxRedirectURI = "https://cube.service.re8ch.com/oauth2/callback"

func cloudDiskClientSecret() string {
	return env("AUTH_OIDC_CLOUD_DISK_CLIENT_SECRET", "")
}

func litellmClientSecret() string {
	return env("AUTH_OIDC_LITELLM_CLIENT_SECRET", "")
}

func cubeSandboxClientSecret() string {
	return env("AUTH_OIDC_CUBE_SANDBOX_CLIENT_SECRET", "")
}

func publicOIDCClientIDs() map[string]bool {
	configured := env("AUTH_OIDC_PUBLIC_CLIENT_IDS", "re8ch-cloud-platform-tool,re8ch-platform-admin,re8ch-tenant")
	clients := map[string]bool{}
	for _, id := range strings.Split(configured, ",") {
		if id = strings.TrimSpace(id); id != "" {
			clients[id] = true
		}
	}
	return clients
}

func stalwartWebUIRedirects() map[string]bool {
	redirects := map[string]bool{}
	for _, raw := range strings.Split(env("AUTH_OIDC_STALWART_WEBUI_REDIRECT_URIS", ""), ",") {
		if raw = strings.TrimSpace(raw); raw != "" {
			u, err := url.Parse(raw)
			if err == nil && u.Scheme == "https" && u.Host != "" && u.User == nil && u.RawQuery == "" && u.Fragment == "" &&
				(stalwartWebUICallback(u.Path) || bulwarkCallback(u.Path) || collaborationCallback(u.Path)) {
				redirects[raw] = true
			}
		}
	}
	return redirects
}

func stalwartWebUICallback(path string) bool {
	return path == "/account/oauth/callback" || path == "/admin/oauth/callback"
}

func collaborationCallback(path string) bool {
	return path == "/collaboration/oauth/callback"
}

func bulwarkCallback(path string) bool {
	parts := strings.Split(path, "/")
	if len(parts) != 4 || parts[0] != "" || parts[2] != "auth" || parts[3] != "callback" {
		return false
	}
	locale := parts[1]
	if len(locale) < 2 || len(locale) > 5 {
		return false
	}
	for _, ch := range locale {
		if ch != '-' && (ch < 'a' || ch > 'z') && (ch < 'A' || ch > 'Z') {
			return false
		}
	}
	return true
}

func loopbackRedirect(raw string) bool {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "http" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return false
	}
	if u.Hostname() != "127.0.0.1" && u.Hostname() != "localhost" {
		return false
	}
	return u.Port() != "" && strings.HasPrefix(u.EscapedPath(), "/callback/")
}

func oidcClient(id, redirect string) (secret string, ok bool) {
	configuredID, configuredSecret, configuredRedirect := upstreamClient()
	if id == cloudDiskClientID && redirect == cloudDiskRedirectURI && cloudDiskClientSecret() != "" {
		return cloudDiskClientSecret(), true
	}
	if id == litellmClientID && redirect == litellmRedirectURI && litellmClientSecret() != "" {
		return litellmClientSecret(), true
	}
	if id == cubeSandboxClientID && redirect == cubeSandboxRedirectURI && cubeSandboxClientSecret() != "" {
		return cubeSandboxClientSecret(), true
	}
	if id == configuredID && redirect == configuredRedirect && id != "" {
		return configuredSecret, true
	}
	if publicOIDCClientIDs()[id] && loopbackRedirect(redirect) {
		return "", true
	}
	if id == "stalwart-webui" && stalwartWebUIRedirects()[redirect] {
		return "", true
	}
	return "", false
}

func oidcTokenClient(id, redirect, grantType string) (secret string, ok bool) {
	if grantType != "refresh_token" {
		return oidcClient(id, redirect)
	}
	if id == cloudDiskClientID && cloudDiskClientSecret() != "" {
		return cloudDiskClientSecret(), true
	}
	if id == litellmClientID && litellmClientSecret() != "" {
		return litellmClientSecret(), true
	}
	if id == cubeSandboxClientID && cubeSandboxClientSecret() != "" {
		return cubeSandboxClientSecret(), true
	}
	configuredID, configuredSecret, _ := upstreamClient()
	if id == configuredID && id != "" {
		return configuredSecret, true
	}
	if publicOIDCClientIDs()[id] {
		return "", true
	}
	if id == "stalwart-webui" && len(stalwartWebUIRedirects()) > 0 {
		return "", true
	}
	return "", false
}

func allowedOIDCAudience(value any) bool {
	audience, ok := value.(string)
	if !ok {
		return false
	}
	if audience == cloudDiskClientID && cloudDiskClientSecret() != "" {
		return true
	}
	if audience == litellmClientID && litellmClientSecret() != "" {
		return true
	}
	if audience == cubeSandboxClientID && cubeSandboxClientSecret() != "" {
		return true
	}
	configuredID, _, _ := upstreamClient()
	return audience == configuredID || publicOIDCClientIDs()[audience] ||
		(audience == "stalwart-webui" && len(stalwartWebUIRedirects()) > 0)
}

func oidcSigningKey() (*rsa.PrivateKey, error) {
	block, _ := pem.Decode([]byte(strings.ReplaceAll(env("AUTH_OIDC_SIGNING_KEY_PEM", ""), "\\n", "\n")))
	if block == nil {
		return nil, errors.New("OIDC signing key is not configured")
	}
	if key, err := x509.ParsePKCS1PrivateKey(block.Bytes); err == nil {
		return key, nil
	}
	value, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, err
	}
	key, ok := value.(*rsa.PrivateKey)
	if !ok {
		return nil, errors.New("OIDC signing key must be RSA")
	}
	return key, nil
}

func keyID(key *rsa.PrivateKey) string {
	der, _ := x509.MarshalPKIXPublicKey(&key.PublicKey)
	hash := sha256.Sum256(der)
	return base64.RawURLEncoding.EncodeToString(hash[:8])
}

func jwtSign(key *rsa.PrivateKey, claims map[string]any) (string, error) {
	header, _ := json.Marshal(map[string]string{"alg": "RS256", "typ": "JWT", "kid": keyID(key)})
	body, _ := json.Marshal(claims)
	input := base64.RawURLEncoding.EncodeToString(header) + "." + base64.RawURLEncoding.EncodeToString(body)
	hash := sha256.Sum256([]byte(input))
	sig, err := rsa.SignPKCS1v15(rand.Reader, key, crypto.SHA256, hash[:])
	if err != nil {
		return "", err
	}
	return input + "." + base64.RawURLEncoding.EncodeToString(sig), nil
}

func jwtVerify(key *rsa.PrivateKey, raw string) (map[string]any, error) {
	parts := strings.Split(raw, ".")
	if len(parts) != 3 {
		return nil, errors.New("invalid token")
	}
	sig, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil {
		return nil, err
	}
	hash := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	if err = rsa.VerifyPKCS1v15(&key.PublicKey, crypto.SHA256, hash[:], sig); err != nil {
		return nil, err
	}
	var header map[string]any
	decoded, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil {
		return nil, err
	}
	if err = json.Unmarshal(decoded, &header); err != nil || header["alg"] != "RS256" || header["kid"] != keyID(key) {
		return nil, errors.New("invalid header")
	}
	decoded, err = base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return nil, err
	}
	var claims map[string]any
	if err = json.Unmarshal(decoded, &claims); err != nil {
		return nil, err
	}
	expiry, ok := claims["exp"].(float64)
	if !ok || claims["iss"] != upstreamIssuer() || !allowedOIDCAudience(claims["aud"]) || int64(expiry) <= time.Now().Unix() {
		return nil, errors.New("expired token")
	}
	return claims, nil
}

func oidcDiscovery(event nuclio.Event) nuclio.Response {
	base := upstreamIssuer()
	return jsonResp(200, map[string]any{
		"issuer": base, "authorization_endpoint": base + "/authorize", "token_endpoint": base + "/token",
		"userinfo_endpoint": base + "/userinfo", "jwks_uri": base + "/jwks",
		"response_types_supported": []string{"code"}, "grant_types_supported": []string{"authorization_code", "refresh_token"},
		"subject_types_supported": []string{"public"}, "id_token_signing_alg_values_supported": []string{"RS256"},
		"scopes_supported":                      []string{"openid", "profile", "email", "groups", "offline_access"},
		"token_endpoint_auth_methods_supported": []string{"none", "client_secret_basic", "client_secret_post"},
		"code_challenge_methods_supported":      []string{"S256"},
		"claims_supported":                      []string{"sub", "email", "email_verified", "name", "groups"},
	}, originOf(event))
}

func oidcJWKS(event nuclio.Event) nuclio.Response {
	key, err := oidcSigningKey()
	if err != nil {
		return errorResp(503, "oidc_unavailable", "Signing key unavailable", originOf(event))
	}
	e := big.NewInt(int64(key.PublicKey.E)).Bytes()
	return jsonResp(200, map[string]any{"keys": []any{map[string]string{
		"kty": "RSA", "use": "sig", "alg": "RS256", "kid": keyID(key),
		"n": base64.RawURLEncoding.EncodeToString(key.PublicKey.N.Bytes()),
		"e": base64.RawURLEncoding.EncodeToString(e),
	}}}, originOf(event))
}

func oidcAuthorize(event nuclio.Event) nuclio.Response {
	q := query(event)
	id, redirect := q.Get("client_id"), q.Get("redirect_uri")
	_, clientOK := oidcClient(id, redirect)
	if !clientOK || q.Get("response_type") != "code" || q.Get("state") == "" || !strings.Contains(" "+q.Get("scope")+" ", " openid ") {
		return errorResp(400, "invalid_request", "Invalid OIDC authorization request", originOf(event))
	}
	if q.Get("code_challenge_method") != "" && q.Get("code_challenge_method") != "S256" {
		return errorResp(400, "invalid_request", "Only S256 PKCE is supported", originOf(event))
	}
	if _, _, err := verifySessionToken(sessionFromEvent(event)); err != nil {
		return redirectResp(upstreamIssuer() + "/start?" + url.Values{"service": []string{"cluster"}, "return_to": []string{upstreamIssuer() + "/authorize?" + q.Encode()}}.Encode())
	}
	code := randomToken(32)
	_, err := rpcMap(routeRW, "auth_oidc_code_issue", map[string]any{
		"p_session_token_hash": sha256Hex(sessionFromEvent(event)), "p_code_hash": sha256Hex(code),
		"p_client_id": id, "p_redirect_uri": redirect, "p_scope": q.Get("scope"), "p_nonce": q.Get("nonce"),
		"p_code_challenge": q.Get("code_challenge"),
	})
	if err != nil {
		return errorResp(401, "unauthorized", "OIDC session unavailable", originOf(event))
	}
	u, _ := url.Parse(redirect)
	values := u.Query()
	values.Set("code", code)
	values.Set("state", q.Get("state"))
	u.RawQuery = values.Encode()
	return redirectResp(u.String())
}

func oidcTokenError(status int, code, description, origin string) nuclio.Response {
	return jsonResp(status, map[string]string{"error": code, "error_description": description}, origin)
}

func oidcToken(event nuclio.Event) nuclio.Response {
	key, err := oidcSigningKey()
	if err != nil {
		return oidcTokenError(503, "server_error", "OIDC provider unavailable", originOf(event))
	}
	form, err := url.ParseQuery(string(event.GetBody()))
	if err != nil || len(event.GetBody()) > 16384 {
		return oidcTokenError(400, "invalid_request", "Invalid token request", originOf(event))
	}
	providedID, providedSecret := form.Get("client_id"), form.Get("client_secret")
	if header := event.GetHeaderString("Authorization"); strings.HasPrefix(header, "Basic ") {
		decoded, decodeErr := base64.StdEncoding.DecodeString(strings.TrimPrefix(header, "Basic "))
		if decodeErr == nil {
			pair := strings.SplitN(string(decoded), ":", 2)
			if len(pair) == 2 {
				providedID, _ = url.QueryUnescape(pair[0])
				providedSecret, _ = url.QueryUnescape(pair[1])
			}
		}
	}
	redirect := form.Get("redirect_uri")
	secret, clientOK := oidcTokenClient(providedID, redirect, form.Get("grant_type"))
	if !clientOK || (secret != "" && subtle.ConstantTimeCompare([]byte(providedSecret), []byte(secret)) != 1) {
		return oidcTokenError(401, "invalid_client", "Token request rejected", originOf(event))
	}
	id := providedID
	var out map[string]any
	refreshToken := ""
	switch form.Get("grant_type") {
	case "authorization_code":
		if redirect == "" || form.Get("code") == "" {
			return oidcTokenError(400, "invalid_grant", "Authorization code is invalid", originOf(event))
		}
		out, err = rpcMap(routeRW, "auth_oidc_code_consume", map[string]any{"p_code_hash": sha256Hex(form.Get("code")), "p_client_id": id, "p_redirect_uri": redirect})
		if err != nil {
			return oidcTokenError(400, "invalid_grant", "Authorization code is invalid", originOf(event))
		}
		challenge := asString(out["codeChallenge"])
		if secret == "" && challenge == "" {
			return oidcTokenError(400, "invalid_grant", "Public clients must use S256 PKCE", originOf(event))
		}
		if challenge != "" {
			computed := sha256.Sum256([]byte(form.Get("code_verifier")))
			if subtle.ConstantTimeCompare([]byte(challenge), []byte(base64.RawURLEncoding.EncodeToString(computed[:]))) != 1 {
				return oidcTokenError(400, "invalid_grant", "PKCE verification failed", originOf(event))
			}
		}
		if strings.Contains(" "+asString(out["scope"])+" ", " offline_access ") {
			refreshToken = randomToken(32)
			_, err = rpcMap(routeRW, "auth_oidc_refresh_issue", map[string]any{"p_session_id": asMap(out["identity"])["sessionId"], "p_token_hash": sha256Hex(refreshToken), "p_client_id": id, "p_scope": out["scope"]})
			if err != nil {
				return oidcTokenError(500, "server_error", "Refresh token unavailable", originOf(event))
			}
		}
	case "refresh_token":
		if form.Get("refresh_token") == "" {
			return oidcTokenError(400, "invalid_grant", "Refresh token missing", originOf(event))
		}
		refreshToken = randomToken(32)
		out, err = rpcMap(routeRW, "auth_oidc_refresh_rotate", map[string]any{"p_old_hash": sha256Hex(form.Get("refresh_token")), "p_new_hash": sha256Hex(refreshToken), "p_client_id": id})
		if err != nil {
			return oidcTokenError(400, "invalid_grant", "Refresh token invalid", originOf(event))
		}
	default:
		return oidcTokenError(400, "unsupported_grant_type", "Grant type unsupported", originOf(event))
	}
	identity := asMap(out["identity"])
	if asString(identity["subject"]) == "" {
		return oidcTokenError(500, "server_error", "OIDC identity unavailable", originOf(event))
	}
	now := time.Now().Unix()
	claims := map[string]any{"iss": upstreamIssuer(), "sub": identity["subject"], "aud": id, "iat": now, "exp": now + 300}
	granted := " " + asString(out["scope"]) + " "
	if strings.Contains(granted, " email ") {
		claims["email"] = identity["email"]
		claims["email_verified"] = identity["emailVerified"]
	}
	if strings.Contains(granted, " profile ") {
		claims["name"] = identity["name"]
	}
	if strings.Contains(granted, " groups ") {
		groups := stringArray(identity["groups"])
		if canonical, groupErr := canonicalOIDCGroups(asString(identity["subject"])); groupErr == nil {
			groups = combineOIDCGroups(groups, canonical)
		} else {
			if id == cloudDiskClientID {
				return oidcTokenError(503, "temporarily_unavailable", "Organization group projection unavailable", originOf(event))
			}
			// Preserve token rotation if the identity projection is briefly down.
			// A later refresh rechecks current organization membership.
			log.Printf("OIDC organization projection unavailable: %v", groupErr)
		}
		claims["groups"] = groups
	}
	if nonce := asString(out["nonce"]); nonce != "" {
		claims["nonce"] = nonce
	}
	claims["token_use"] = "id"
	idToken, err := jwtSign(key, claims)
	if err != nil {
		return oidcTokenError(500, "server_error", "Token signing failed", originOf(event))
	}
	claims["token_use"] = "access"
	claims["scope"] = out["scope"]
	accessToken, err := jwtSign(key, claims)
	if err != nil {
		return oidcTokenError(500, "server_error", "Token signing failed", originOf(event))
	}
	response := map[string]any{"access_token": accessToken, "id_token": idToken, "token_type": "Bearer", "expires_in": 300, "scope": out["scope"]}
	if refreshToken != "" {
		response["refresh_token"] = refreshToken
	}
	return jsonResp(200, response, originOf(event))
}

func oidcUserInfo(event nuclio.Event) nuclio.Response {
	key, err := oidcSigningKey()
	if err != nil {
		return errorResp(503, "oidc_unavailable", "OIDC provider unavailable", originOf(event))
	}
	header := event.GetHeaderString("Authorization")
	if !strings.HasPrefix(header, "Bearer ") {
		return errorResp(http.StatusUnauthorized, "invalid_token", "Bearer token required", originOf(event))
	}
	claims, err := jwtVerify(key, strings.TrimPrefix(header, "Bearer "))
	if err != nil || claims["token_use"] != "access" {
		return errorResp(http.StatusUnauthorized, "invalid_token", "Bearer token invalid", originOf(event))
	}
	return jsonResp(200, map[string]any{"sub": claims["sub"], "email": claims["email"], "email_verified": claims["email_verified"], "name": claims["name"], "groups": claims["groups"]}, originOf(event))
}
