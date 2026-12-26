package main

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

var (
	httpClient      = &http.Client{Timeout: 30 * time.Second}
	apiBaseURL      = env("API_BASE_URL", "https://api.re8ch.com/auth")
	publicBaseURL   = env("PUBLIC_API_BASE_URL", apiBaseURL)
	cookieName      = env("AUTH_GATEWAY_COOKIE_NAME", "re8ch_sso")
	stateCookieName = env("AUTH_GATEWAY_STATE_COOKIE_NAME", "re8ch_login_state")
	cookieDomain    = env("AUTH_GATEWAY_COOKIE_DOMAIN", ".re8ch.com")
	cookieSecret    = env("AUTH_GATEWAY_COOKIE_SECRET", "")
	internalToken   = env("AUTH_GATEWAY_INTERNAL_TOKEN", "")
	sessionTTL      = durationEnv("AUTH_GATEWAY_SESSION_TTL", 30*24*time.Hour)
	stateTTL        = durationEnv("AUTH_GATEWAY_STATE_TTL", 10*time.Minute)
	otpTTL          = durationEnv("AUTH_EMAIL_OTP_TTL", 10*time.Minute)
	defaultReturn   = env("AUTH_GATEWAY_DEFAULT_RETURN_URL", "https://re8ch.com")
	serviceRole     = env("AUTH_SERVICE_ROLE", "auth_app_rw")
	jwtSecret       = env("PGRST_JWT_SECRET", "")

	googleClientID     = firstEnv("GOOGLE_OIDC_CLIENT_ID", "AUTH_GOOGLE_CLIENT_ID")
	googleClientSecret = firstEnv("GOOGLE_OIDC_CLIENT_SECRET", "AUTH_GOOGLE_CLIENT_SECRET")
	otpExposeCode      = boolEnv("AUTH_EMAIL_OTP_EXPOSE_CODE", false)
	emailDelivery      = env("AUTH_EMAIL_DELIVERY", "")
	smtpHost           = env("AUTH_SMTP_HOST", "")
	smtpPort           = intEnv("AUTH_SMTP_PORT", 465)
	smtpTLSMode        = env("AUTH_SMTP_TLS_MODE", "auto")
	smtpTimeout        = durationEnv("AUTH_SMTP_TIMEOUT", 20*time.Second)
	smtpUsername       = firstEnv("AUTH_SMTP_USERNAME", "AUTH_EMAIL_USERNAME")
	smtpPassword       = firstEnv("AUTH_SMTP_PASSWORD", "AUTH_EMAIL_PASSWORD")
	smtpFrom           = firstEnv("AUTH_SMTP_FROM", "AUTH_EMAIL_FROM")
	smtpFromName       = env("AUTH_SMTP_FROM_NAME", "RE8CH Business")

	phoneOTPExposeCode = boolEnv("AUTH_PHONE_OTP_EXPOSE_CODE", boolEnv("PHONE_SMS_EXPOSE_CODE", false))
	phoneSMSDelivery   = env("AUTH_PHONE_SMS_DELIVERY", "")
	aliyunSMSMock      = boolEnv("PHONE_SMS_MOCK", false)
	aliyunSMSAccessKey = env("ALIYUN_SMS_ACCESS_KEY_ID", "")
	aliyunSMSSecret    = env("ALIYUN_SMS_ACCESS_KEY_SECRET", "")
	aliyunSMSSignName  = env("ALIYUN_SMS_SIGN_NAME", "")
	aliyunSMSTemplate  = firstEnv("ALIYUN_SMS_TEMPLATE_CODE_LOGIN", "ALIYUN_SMS_TEMPLATE_CODE_REGISTER", "ALIYUN_SMS_TEMPLATE_CODE")
	aliyunSMSRegion    = env("ALIYUN_SMS_REGION_ID", "cn-hangzhou")
	aliyunSMSEndpoint  = env("ALIYUN_SMS_ENDPOINT", "dysmsapi.aliyuncs.com")
)

type identity struct {
	Subject        string         `json:"subject"`
	Issuer         string         `json:"issuer"`
	Email          string         `json:"email"`
	EmailVerified  bool           `json:"emailVerified"`
	Phone          string         `json:"phone,omitempty"`
	Name           string         `json:"name"`
	AvatarURL      string         `json:"avatarUrl"`
	Provider       string         `json:"provider"`
	Groups         []string       `json:"groups"`
	Organizations  []organization `json:"organizations,omitempty"`
	SessionID      string         `json:"sessionId"`
	DeviceID       string         `json:"deviceId"`
	FleetDeviceID  string         `json:"fleetDeviceId,omitempty"`
	DeviceTrust    string         `json:"deviceTrust,omitempty"`
	AuthMethods    []string       `json:"amr,omitempty"`
	AssuranceLevel string         `json:"acr,omitempty"`
	ExpiresAt      time.Time      `json:"expiresAt"`
}

type organization struct {
	TenantRef   string `json:"tenantRef"`
	DisplayName string `json:"displayName"`
	Role        string `json:"role"`
}

type oauthState struct {
	State       string    `json:"state"`
	Nonce       string    `json:"nonce"`
	Verifier    string    `json:"verifier"`
	Provider    string    `json:"provider"`
	Service     string    `json:"service"`
	ReturnTo    string    `json:"returnTo"`
	RedirectURI string    `json:"redirectUri"`
	CreatedAt   time.Time `json:"createdAt"`
	ExpiresAt   time.Time `json:"expiresAt"`
}

type sessionEnvelope struct {
	Token     string
	TokenHash string
	ExpiresAt time.Time
}

type rpcCaller interface {
	Call(route string, name string, payload map[string]any, auth string) (any, error)
}

type oidcProviderConfig struct {
	Name         string
	Issuer       string
	ClientID     string
	ClientSecret string
	Scopes       []string
}

func env(key, fallback string) string {
	if value := strings.TrimSpace(os.Getenv(key)); value != "" {
		return value
	}
	return fallback
}

func firstEnv(keys ...string) string {
	for _, key := range keys {
		if value := strings.TrimSpace(os.Getenv(key)); value != "" {
			return value
		}
	}
	return ""
}

func firstNonEmpty(values ...string) string {
	for _, value := range values {
		if value = strings.TrimSpace(value); value != "" {
			return value
		}
	}
	return ""
}

func boolEnv(key string, fallback bool) bool {
	switch strings.ToLower(strings.TrimSpace(os.Getenv(key))) {
	case "1", "true", "yes", "on":
		return true
	case "0", "false", "no", "off":
		return false
	default:
		return fallback
	}
}

func intEnv(key string, fallback int) int {
	value, err := strconv.Atoi(strings.TrimSpace(os.Getenv(key)))
	if err != nil || value <= 0 {
		return fallback
	}
	return value
}

func durationEnv(key string, fallback time.Duration) time.Duration {
	value, err := time.ParseDuration(strings.TrimSpace(os.Getenv(key)))
	if err != nil || value <= 0 {
		return fallback
	}
	return value
}

func trimSlash(raw string) string { return strings.TrimRight(strings.TrimSpace(raw), "/") }

func randomToken(n int) string {
	raw := make([]byte, n)
	if _, err := rand.Read(raw); err != nil {
		panic(err)
	}
	return base64.RawURLEncoding.EncodeToString(raw)
}

func randomDigits(n int) string {
	raw := make([]byte, n)
	if _, err := rand.Read(raw); err != nil {
		panic(err)
	}
	out := make([]byte, n)
	for i, b := range raw {
		out[i] = byte('0' + int(b)%10)
	}
	return string(out)
}

func b64(raw []byte) string { return base64.RawURLEncoding.EncodeToString(raw) }

func b64decode(raw string) ([]byte, error) { return base64.RawURLEncoding.DecodeString(raw) }

func signingKey() []byte {
	if cookieSecret != "" {
		return []byte(cookieSecret)
	}
	if googleClientSecret != "" {
		return []byte(googleClientSecret)
	}
	return []byte("dev-only-re8ch-auth-gateway-cookie-secret")
}

func sign(raw []byte) string {
	mac := hmac.New(sha256.New, signingKey())
	mac.Write(raw)
	return b64(mac.Sum(nil))
}

func encodeSigned(value any) string {
	raw, _ := json.Marshal(value)
	return b64(raw) + "." + sign(raw)
}

func decodeSigned(raw string, out any) error {
	parts := strings.Split(raw, ".")
	if len(parts) != 2 {
		return errors.New("invalid signed value")
	}
	body, err := b64decode(parts[0])
	if err != nil {
		return err
	}
	if subtle.ConstantTimeCompare([]byte(sign(body)), []byte(parts[1])) != 1 {
		return errors.New("invalid signature")
	}
	return json.Unmarshal(body, out)
}

func sha256Hex(raw string) string {
	sum := sha256.Sum256([]byte(raw))
	return hex.EncodeToString(sum[:])
}

func otpHash(email, code string) string {
	return sha256Hex(strings.ToLower(strings.TrimSpace(email)) + ":" + strings.TrimSpace(code) + ":" + string(signingKey()))
}

func deviceKey(event nuclio.Event) string {
	ua := event.GetHeaderString("User-Agent")
	ip := clientIP(event)
	return sha256Hex(ua + "|" + ip)
}

func clientIP(event nuclio.Event) string {
	if raw := strings.TrimSpace(event.GetHeaderString("X-Forwarded-For")); raw != "" {
		return strings.TrimSpace(strings.Split(raw, ",")[0])
	}
	if raw := strings.TrimSpace(event.GetHeaderString("X-Real-IP")); raw != "" {
		return raw
	}
	return ""
}

func asMap(value any) map[string]any {
	if out, ok := value.(map[string]any); ok {
		return out
	}
	return map[string]any{}
}

func asArray(value any) []any {
	if out, ok := value.([]any); ok {
		return out
	}
	return []any{}
}

func asString(value any) string {
	if value == nil {
		return ""
	}
	return strings.TrimSpace(fmt.Sprint(value))
}

func asBool(value any) bool {
	switch typed := value.(type) {
	case bool:
		return typed
	case string:
		return strings.EqualFold(typed, "true")
	default:
		return false
	}
}

func stringArray(raw any) []string {
	out := []string{}
	switch v := raw.(type) {
	case []any:
		for _, item := range v {
			if text := strings.TrimSpace(fmt.Sprint(item)); text != "" {
				out = append(out, text)
			}
		}
	case []string:
		for _, item := range v {
			if item = strings.TrimSpace(item); item != "" {
				out = append(out, item)
			}
		}
	case string:
		for _, item := range strings.FieldsFunc(v, func(r rune) bool { return r == ',' || r == ';' || r == ' ' }) {
			if item = strings.TrimSpace(item); item != "" {
				out = append(out, item)
			}
		}
	}
	return out
}

func int64Claim(raw any) int64 {
	switch typed := raw.(type) {
	case float64:
		return int64(typed)
	case int64:
		return typed
	case int:
		return int64(typed)
	case json.Number:
		n, _ := typed.Int64()
		return n
	case string:
		n, _ := strconv.ParseInt(typed, 10, 64)
		return n
	default:
		return 0
	}
}

func safeService(raw string) string {
	raw = strings.ToLower(strings.TrimSpace(raw))
	switch raw {
	case "re8ch", "image", "ledger", "qwen", "cluster", "observable", "anycam", "anysite", "anysiteonearth", "codex":
		if raw == "anysiteonearth" {
			return "anysite"
		}
		return raw
	default:
		return "image"
	}
}

func safeReturnTo(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return defaultReturn
	}
	if strings.HasPrefix(raw, "/") && !strings.HasPrefix(raw, "//") {
		return raw
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || !strings.HasSuffix(strings.ToLower(u.Hostname()), ".re8ch.com") {
		return defaultReturn
	}
	return u.String()
}

func requestPath(event nuclio.Event) string {
	path := strings.Split(event.GetPath(), "?")[0]
	path = "/" + strings.TrimLeft(path, "/")
	for _, prefix := range []string{"/api/auth", "/auth"} {
		if path == prefix {
			return "/"
		}
		if strings.HasPrefix(path, prefix+"/") {
			return strings.TrimPrefix(path, prefix)
		}
	}
	return path
}

func requestURL(event nuclio.Event) *url.URL {
	raw := event.GetURL()
	if raw == "" || strings.HasPrefix(raw, "/") {
		proto := event.GetHeaderString("X-Forwarded-Proto")
		if proto == "" {
			proto = "https"
		}
		host := event.GetHeaderString("X-Forwarded-Host")
		if host == "" {
			host = event.GetHeaderString("Host")
		}
		raw = proto + "://" + host + event.GetPath()
	}
	u, err := url.Parse(raw)
	if err != nil {
		return &url.URL{}
	}
	return u
}

func query(event nuclio.Event) url.Values {
	return requestURL(event).Query()
}

func callbackURL(_ nuclio.Event, provider string) string {
	return trimSlash(publicBaseURL) + "/callback/" + provider
}
