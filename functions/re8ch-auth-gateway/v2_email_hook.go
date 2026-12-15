package main

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/mail"
	"regexp"
	"strconv"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

// The standard-webhooks signature is verified before reading any token. GoTrue
// keeps token issuance authority; this hook controls whether email can carry it.
var identityEmailHookSecret = env("IDENTITY_SEND_EMAIL_HOOK_SECRET", "")
var identityJWTSecret = env("IDENTITY_PGRST_JWT_SECRET", "")

func verifyStandardIdentityHook(event nuclio.Event, hookSecret string) error {
	secret := strings.TrimPrefix(hookSecret, "v1,whsec_")
	key, err := base64.StdEncoding.DecodeString(secret)
	if err != nil || len(key) < 32 {
		return errors.New("email hook secret is not configured")
	}
	id, timestamp, signature := event.GetHeaderString("Webhook-Id"),
		event.GetHeaderString("Webhook-Timestamp"), event.GetHeaderString("Webhook-Signature")
	if id == "" || timestamp == "" || signature == "" || len(event.GetBody()) > 16384 {
		return errors.New("invalid email hook request")
	}
	seconds, err := strconv.ParseInt(timestamp, 10, 64)
	if err != nil || time.Since(time.Unix(seconds, 0)) > 5*time.Minute ||
		time.Until(time.Unix(seconds, 0)) > 5*time.Minute {
		return errors.New("expired email hook request")
	}
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte(id + "." + timestamp + "."))
	mac.Write(event.GetBody())
	expected := mac.Sum(nil)
	for _, candidate := range strings.Fields(signature) {
		if !strings.HasPrefix(candidate, "v1,") {
			continue
		}
		provided, err := base64.StdEncoding.DecodeString(strings.TrimPrefix(candidate, "v1,"))
		if err == nil && hmac.Equal(provided, expected) {
			return nil
		}
	}
	return errors.New("email hook signature invalid")
}

func verifyIdentityEmailHook(event nuclio.Event) error {
	return verifyStandardIdentityHook(event, identityEmailHookSecret)
}

func emailHookAuthorized(userID, email, action string) (bool, error) {
	payload, _ := json.Marshal(map[string]string{
		"p_user_id": userID, "p_email": email, "p_action": action,
	})
	req, err := http.NewRequest(http.MethodPost, identityRWURL+"/rpc/email_hook_authorization", bytes.NewReader(payload))
	if err != nil {
		return false, err
	}
	req.Header.Set("Authorization", identityServiceAuth())
	req.Header.Set("Content-Type", "application/json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return false, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return false, errors.New("contact authority unavailable")
	}
	var allowed bool
	err = json.NewDecoder(io.LimitReader(resp.Body, 1024)).Decode(&allowed)
	return allowed, err
}

func identityServiceAuth() string {
	// The identity PostgREST authenticator serves the reviewed api schema.
	// Its service JWT has the same configured signing key as the auth gateway.
	secret := identityJWTSecret
	if secret == "" {
		secret = jwtSecret
	}
	if secret == "" {
		return ""
	}
	now := time.Now().Unix()
	header, _ := json.Marshal(map[string]string{"alg": "HS256", "typ": "JWT"})
	claims, _ := json.Marshal(map[string]any{"role": "identity_service", "iat": now, "exp": now + 60})
	input := base64.RawURLEncoding.EncodeToString(header) + "." + base64.RawURLEncoding.EncodeToString(claims)
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(input))
	return "Bearer " + input + "." + base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

var signupCode = regexp.MustCompile("^[0-9]{6,10}$")
var signupSubject = regexp.MustCompile("^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$")

func v2SendEmailHook(event nuclio.Event) nuclio.Response {
	if err := verifyIdentityEmailHook(event); err != nil {
		return errorResp(401, "invalid_hook", err.Error(), "")
	}
	var payload struct {
		User struct {
			EmailConfirmedAt *string `json:"email_confirmed_at"`
			Metadata         struct {
				Provider string `json:"provider"`
			} `json:"app_metadata"`
			ID       string `json:"id"`
			Email    string `json:"email"`
			NewEmail string `json:"new_email"`
		} `json:"user"`
		EmailData struct {
			Token    string `json:"token"`
			TokenNew string `json:"token_new"`
			Action   string `json:"email_action_type"`
		} `json:"email_data"`
	}
	if json.Unmarshal(event.GetBody(), &payload) != nil || payload.User.ID == "" {
		return errorResp(400, "invalid_payload", "Invalid email hook payload", "")
	}
	action := payload.EmailData.Action
	to, code := payload.User.Email, payload.EmailData.Token
	if action == "email_change" {
		to = payload.User.NewEmail
		code = payload.EmailData.TokenNew
		if code == "" {
			code = payload.EmailData.Token
		}
	}
	if to == "" || code == "" {
		return errorResp(400, "invalid_payload", "Email destination or code missing", "")
	}
	if action == "signup" {
		// GoTrue sends this signed challenge before the signup transaction commits.
		// Delivery proves no ownership and grants no contact or login privileges.
		addr, err := mail.ParseAddress(to)
		if payload.User.Metadata.Provider != "email" || payload.User.EmailConfirmedAt != nil || payload.User.NewEmail != "" || payload.EmailData.TokenNew != "" ||
			!signupSubject.MatchString(payload.User.ID) || err != nil || addr.Address != to || len(to) > 254 || !signupCode.MatchString(code) {
			return errorResp(403, "invalid_signup", "Expected an initial email signup challenge", "")
		}
	} else {
		allowed, err := emailHookAuthorized(payload.User.ID, to, action)
		if err != nil {
			return errorResp(503, "contact_authority_unavailable", "Contact authority unavailable", "")
		}
		if !allowed {
			return errorResp(403, "email_not_verified", "Email is not a verified contact", "")
		}
	}
	if err := sendOTP(otpMail{To: to, Code: code, Service: "RE8CH Auth", ExpiresAt: time.Now().Add(10 * time.Minute)}); err != nil {
		return errorResp(503, "email_delivery_failed", "Email delivery failed", "")
	}
	return jsonResp(200, map[string]any{}, "")
}
