package main

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/coreos/go-oidc/v3/oidc"
	"golang.org/x/oauth2"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

type provider interface {
	Name() string
	StartLogin(event nuclio.Event, service, returnTo string) nuclio.Response
	HandleCallback(event nuclio.Event) nuclio.Response
}

func providerFor(name string) provider {
	normalized := strings.ToLower(strings.TrimSpace(name))
	switch normalized {
	case "github":
		return githubLoginProvider{}
	case "google", "google_oidc":
		return oidcLoginProvider{config: oidcConfigFor("google")}
	case "authentik", "passkey", "webauthn":
		return oidcLoginProvider{config: oidcConfigFor("authentik")}
	case "dex":
		return oidcLoginProvider{config: oidcConfigFor("dex")}
	case "email", "email_otp":
		return emailOTPProvider{}
	case "phone", "phone_otp", "sms":
		return phoneOTPProvider{}
	case "apple", "apple_oidc":
		return oidcLoginProvider{config: oidcConfigFor("apple")}
	case "wechat", "wechat_oauth":
		return reservedProvider{name: normalized}
	default:
		if cfg := oidcConfigFor(normalized); cfg.Name != "" {
			return oidcLoginProvider{config: cfg}
		}
		return nil
	}
}

type githubLoginProvider struct{}

func (githubLoginProvider) Name() string { return "github" }

func githubOAuthConfig(redirectURI string) *oauth2.Config {
	return &oauth2.Config{
		ClientID: firstEnv("GITHUB_OAUTH_CLIENT_ID"), ClientSecret: firstEnv("GITHUB_OAUTH_CLIENT_SECRET"),
		RedirectURL: redirectURI, Scopes: []string{"read:org", "user:email"},
		Endpoint: oauth2.Endpoint{AuthURL: "https://github.com/login/oauth/authorize", TokenURL: "https://github.com/login/oauth/access_token"},
	}
}

func (githubLoginProvider) StartLogin(event nuclio.Event, service, returnTo string) nuclio.Response {
	if firstEnv("GITHUB_OAUTH_CLIENT_ID") == "" || firstEnv("GITHUB_OAUTH_CLIENT_SECRET") == "" {
		return errorResp(503, "github_not_configured", "GitHub OAuth is not configured", originOf(event))
	}
	created := time.Now()
	st := oauthState{State: randomToken(24), Provider: "github", Service: service, ReturnTo: returnTo,
		RedirectURI: callbackURL(event, "github"), CreatedAt: created, ExpiresAt: created.Add(stateTTL)}
	return redirectResp(githubOAuthConfig(st.RedirectURI).AuthCodeURL(st.State),
		cookieHeader(stateCookieName, encodeSigned(st), st.ExpiresAt, int(time.Until(st.ExpiresAt).Seconds())))
}

func githubAPI(ctx context.Context, token, path string, out any) error {
	req, err := http.NewRequestWithContext(ctx, "GET", "https://api.github.com"+path, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Accept", "application/vnd.github+json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("GitHub API returned %d", resp.StatusCode)
	}
	return json.NewDecoder(resp.Body).Decode(out)
}

func (githubLoginProvider) HandleCallback(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	var st oauthState
	if err := decodeSigned(readCookie(event.GetHeaderString("Cookie"), stateCookieName), &st); err != nil {
		return errorResp(400, "invalid_state", "OAuth state is invalid", origin)
	}
	q := query(event)
	if st.Provider != "github" || time.Now().After(st.ExpiresAt) || q.Get("state") == "" || q.Get("state") != st.State || q.Get("code") == "" {
		return errorResp(400, "invalid_state", "OAuth state mismatch", origin)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	token, err := githubOAuthConfig(st.RedirectURI).Exchange(ctx, q.Get("code"))
	if err != nil {
		return errorResp(502, "token_exchange_failed", "GitHub login failed", origin)
	}
	var user struct {
		ID        int64  `json:"id"`
		Login     string `json:"login"`
		Name      string `json:"name"`
		AvatarURL string `json:"avatar_url"`
	}
	var emails []struct {
		Email    string `json:"email"`
		Verified bool   `json:"verified"`
		Primary  bool   `json:"primary"`
	}
	var teams []struct {
		Slug         string `json:"slug"`
		Organization struct {
			Login string `json:"login"`
		} `json:"organization"`
	}
	var orgs []struct {
		Login string `json:"login"`
	}
	if err := githubAPI(ctx, token.AccessToken, "/user", &user); err != nil || user.ID <= 0 {
		return errorResp(502, "github_profile_failed", "GitHub identity unavailable", origin)
	}
	if err := githubAPI(ctx, token.AccessToken, "/user/emails?per_page=100", &emails); err != nil {
		return errorResp(502, "github_email_failed", "GitHub verified email unavailable", origin)
	}
	if err := githubAPI(ctx, token.AccessToken, "/user/teams?per_page=100", &teams); err != nil {
		return errorResp(502, "github_teams_failed", "GitHub teams unavailable", origin)
	}
	if err := githubAPI(ctx, token.AccessToken, "/user/orgs?per_page=100", &orgs); err != nil {
		return errorResp(502, "github_orgs_failed", "GitHub organization membership unavailable", origin)
	}
	email := ""
	for _, value := range emails {
		if value.Verified && (email == "" || value.Primary) {
			email = strings.ToLower(value.Email)
		}
		if value.Verified && value.Primary {
			break
		}
	}
	if email == "" {
		email = fmt.Sprintf("github-%d@account.re8ch.local", user.ID)
	}
	groups := make([]string, 0, len(teams))
	organizations := map[string]bool{}
	for _, organization := range orgs {
		if organization.Login != "" {
			organizations[strings.ToLower(organization.Login)] = true
		}
	}
	for _, team := range teams {
		if team.Organization.Login != "" && team.Slug != "" {
			groups = append(groups, team.Organization.Login+":"+team.Slug)
			organizations[strings.ToLower(team.Organization.Login)] = true
		}
	}
	if allowed := strings.FieldsFunc(strings.ToLower(env("GITHUB_ALLOWED_ORGS", "re8ch")), func(r rune) bool { return r == ',' || r == ';' || r == ' ' }); len(allowed) > 0 {
		permitted := false
		for _, organization := range allowed {
			if organizations[strings.TrimSpace(organization)] {
				permitted = true
				break
			}
		}
		if !permitted {
			return errorResp(403, "github_enterprise_membership_required", "RE8CH GitHub organization membership is required", origin)
		}
	}
	sess := newSessionEnvelope()
	out, err := rpcMap(routeRW, "auth_identity_upsert_context", map[string]any{
		"p_provider": "github", "p_external_subject": fmt.Sprint(user.ID), "p_external_issuer": "https://github.com",
		"p_email": email, "p_email_verified": !strings.HasSuffix(email, "@account.re8ch.local"),
		"p_name": firstNonEmpty(user.Name, user.Login), "p_avatar_url": user.AvatarURL, "p_groups": groups,
		"p_service": st.Service, "p_session_token_hash": sess.TokenHash, "p_session_expires_at": sess.ExpiresAt.Format(time.RFC3339),
		"p_device_key": deviceKey(event), "p_user_agent": event.GetHeaderString("User-Agent"), "p_ip": clientIP(event),
		"p_raw_claims": map[string]any{"login": user.Login, "id": user.ID}, "p_auth_methods": []string{"github_oauth"},
	})
	if err != nil {
		return errorResp(500, "identity_upsert_failed", "GitHub identity could not be stored", origin)
	}
	if _, err := identityFromMap(out); err != nil {
		return errorResp(500, "identity_failed", "GitHub identity is incomplete", origin)
	}
	target := st.ReturnTo
	if strings.HasPrefix(target, "/") {
		u := requestURL(event)
		target = u.Scheme + "://" + u.Host + target
	}
	return redirectResp(target, sessionCookie(sess.Token, sess.ExpiresAt), clearCookie(stateCookieName))
}

type reservedProvider struct{ name string }

func (p reservedProvider) Name() string { return p.name }
func (p reservedProvider) StartLogin(event nuclio.Event, _, _ string) nuclio.Response {
	return errorResp(http.StatusNotImplemented, "provider_reserved", "Provider is reserved but not enabled in v1", originOf(event))
}
func (p reservedProvider) HandleCallback(event nuclio.Event) nuclio.Response {
	return errorResp(http.StatusNotImplemented, "provider_reserved", "Provider is reserved but not enabled in v1", originOf(event))
}

type emailOTPProvider struct{}

func (p emailOTPProvider) Name() string { return "email_otp" }
func (p emailOTPProvider) StartLogin(event nuclio.Event, service, returnTo string) nuclio.Response {
	return errorResp(http.StatusMethodNotAllowed, "use_otp_start", "Use POST /auth/otp/start for email OTP", originOf(event))
}
func (p emailOTPProvider) HandleCallback(event nuclio.Event) nuclio.Response {
	return errorResp(http.StatusMethodNotAllowed, "use_otp_verify", "Use POST /auth/otp/verify for email OTP", originOf(event))
}

func startEmailOTP(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	body := parseBody(event)
	email := strings.ToLower(strings.TrimSpace(asString(body["email"])))
	if !strings.Contains(email, "@") {
		return errorResp(400, "invalid_email", "Valid email is required", origin)
	}
	service := safeService(asString(body["service"]))
	returnTo := safeReturnTo(asString(body["returnTo"]))
	code := randomDigits(6)
	token := randomToken(24)
	expires := time.Now().Add(otpTTL)
	delivery := otpDeliveryMode()
	out, err := rpcMap(routeRW, "auth_otp_issue", map[string]any{
		"p_email":      email,
		"p_service":    service,
		"p_return_to":  returnTo,
		"p_token_hash": sha256Hex(token),
		"p_code_hash":  otpHash(email, code),
		"p_expires_at": expires.Format(time.RFC3339),
		"p_ip":         clientIP(event),
		"p_user_agent": event.GetHeaderString("User-Agent"),
		"p_delivery":   delivery,
		"p_provider":   "email_otp",
	})
	if err != nil {
		return errorResp(500, "otp_issue_failed", err.Error(), origin)
	}
	if err := sendOTP(otpMail{To: email, Code: code, Service: service, ExpiresAt: expires}); err != nil {
		return errorResp(502, "otp_delivery_failed", err.Error(), origin)
	}
	if delivery == "log" || otpExposeCode {
		log.Printf("re8ch-auth email_otp email=%s service=%s code=%s expires=%s", email, service, code, expires.Format(time.RFC3339))
	} else {
		log.Printf("re8ch-auth email_otp email=%s service=%s delivery=%s expires=%s", email, service, delivery, expires.Format(time.RFC3339))
	}
	resp := map[string]any{
		"ok":          true,
		"challengeId": out["challengeId"],
		"expiresAt":   out["expiresAt"],
		"delivery":    delivery,
	}
	if otpExposeCode {
		resp["debugCode"] = code
	}
	return jsonResp(202, resp, origin)
}

func verifyEmailOTP(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	body := parseBody(event)
	email := strings.ToLower(strings.TrimSpace(asString(body["email"])))
	code := strings.TrimSpace(asString(body["code"]))
	if !strings.Contains(email, "@") || code == "" {
		return errorResp(400, "invalid_request", "Email and OTP code are required", origin)
	}
	service := safeService(asString(body["service"]))
	sess := newSessionEnvelope()
	out, err := rpcMap(routeRW, "auth_otp_consume", map[string]any{
		"p_email":              email,
		"p_code_hash":          otpHash(email, code),
		"p_service":            service,
		"p_session_token_hash": sess.TokenHash,
		"p_session_expires_at": sess.ExpiresAt.Format(time.RFC3339),
		"p_device_key":         deviceKey(event),
		"p_user_agent":         event.GetHeaderString("User-Agent"),
		"p_ip":                 clientIP(event),
	})
	if err != nil {
		return errorResp(401, "otp_verify_failed", err.Error(), origin)
	}
	id, err := identityFromMap(out)
	if err != nil {
		return errorResp(500, "identity_failed", err.Error(), origin)
	}
	return jsonResp(200, map[string]any{"identity": id}, origin, sessionCookie(sess.Token, sess.ExpiresAt))
}

type phoneOTPProvider struct{}

func (p phoneOTPProvider) Name() string { return "phone_otp" }
func (p phoneOTPProvider) StartLogin(event nuclio.Event, _, _ string) nuclio.Response {
	return errorResp(http.StatusMethodNotAllowed, "use_phone_start", "Use POST /auth/phone/start for phone OTP", originOf(event))
}
func (p phoneOTPProvider) HandleCallback(event nuclio.Event) nuclio.Response {
	return errorResp(http.StatusMethodNotAllowed, "use_phone_verify", "Use POST /auth/phone/verify for phone OTP", originOf(event))
}

func startPhoneOTP(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	body := parseBody(event)
	phone, err := normalizePhone(asString(body["phone"]))
	if err != nil {
		return errorResp(400, "invalid_phone", err.Error(), origin)
	}
	service := safeService(asString(body["service"]))
	returnTo := safeReturnTo(asString(body["returnTo"]))
	code := randomDigits(6)
	token := randomToken(24)
	expires := time.Now().Add(otpTTL)
	delivery := phoneOTPDeliveryMode()
	target := phoneIdentityTarget(phone)
	out, err := rpcMap(routeRW, "auth_otp_issue", map[string]any{
		"p_email":      target,
		"p_service":    service,
		"p_return_to":  returnTo,
		"p_token_hash": sha256Hex(token),
		"p_code_hash":  otpHash(target, code),
		"p_expires_at": expires.Format(time.RFC3339),
		"p_ip":         clientIP(event),
		"p_user_agent": event.GetHeaderString("User-Agent"),
		"p_delivery":   delivery,
		"p_provider":   "phone_otp",
	})
	if err != nil {
		return errorResp(500, "phone_otp_issue_failed", err.Error(), origin)
	}
	if err := sendPhoneOTP(phone, code, service); err != nil {
		return errorResp(502, "phone_otp_delivery_failed", err.Error(), origin)
	}
	if delivery == "log" || phoneOTPExposeCode {
		log.Printf("re8ch-auth phone_otp phone=%s service=%s code=%s expires=%s", maskPhone(phone), service, code, expires.Format(time.RFC3339))
	} else {
		log.Printf("re8ch-auth phone_otp phone=%s service=%s delivery=%s expires=%s", maskPhone(phone), service, delivery, expires.Format(time.RFC3339))
	}
	resp := map[string]any{
		"ok":          true,
		"phone":       phone,
		"challengeId": out["challengeId"],
		"expiresAt":   out["expiresAt"],
		"delivery":    delivery,
	}
	if phoneOTPExposeCode {
		resp["debugCode"] = code
	}
	return jsonResp(202, resp, origin)
}

func verifyPhoneOTP(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	body := parseBody(event)
	phone, err := normalizePhone(asString(body["phone"]))
	if err != nil {
		return errorResp(400, "invalid_phone", err.Error(), origin)
	}
	code := strings.TrimSpace(asString(body["code"]))
	if code == "" {
		return errorResp(400, "invalid_request", "Phone and OTP code are required", origin)
	}
	service := safeService(asString(body["service"]))
	target := phoneIdentityTarget(phone)
	sess := newSessionEnvelope()
	out, err := rpcMap(routeRW, "auth_otp_consume_provider", map[string]any{
		"p_provider":           "phone_otp",
		"p_target":             target,
		"p_code_hash":          otpHash(target, code),
		"p_service":            service,
		"p_session_token_hash": sess.TokenHash,
		"p_session_expires_at": sess.ExpiresAt.Format(time.RFC3339),
		"p_device_key":         deviceKey(event),
		"p_user_agent":         event.GetHeaderString("User-Agent"),
		"p_ip":                 clientIP(event),
	})
	if err != nil {
		return errorResp(401, "phone_otp_verify_failed", err.Error(), origin)
	}
	id, err := identityFromMap(out)
	if err != nil {
		return errorResp(500, "identity_failed", err.Error(), origin)
	}
	return jsonResp(200, map[string]any{"identity": id}, origin, sessionCookie(sess.Token, sess.ExpiresAt))
}

func passwordRegister(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	body := parseBody(event)
	email := strings.ToLower(strings.TrimSpace(asString(body["email"])))
	password := asString(body["password"])
	name := strings.TrimSpace(asString(body["name"]))
	if !strings.Contains(email, "@") || password == "" {
		return errorResp(400, "invalid_request", "Email and password are required", origin)
	}
	if len(password) < 8 {
		return errorResp(400, "password_too_short", "Password must be at least 8 characters", origin)
	}
	passwordHash, err := hashPassword(password)
	if err != nil {
		return errorResp(500, "password_hash_failed", "Could not prepare password", origin)
	}
	out, err := rpcMap(routeRW, "auth_password_set", map[string]any{
		"p_email":         email,
		"p_password_hash": passwordHash,
		"p_name":          name,
	})
	if err != nil {
		return errorResp(409, "register_failed", err.Error(), origin)
	}
	return jsonResp(201, map[string]any{"ok": true, "user": out}, origin)
}

func passwordLogin(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	body := parseBody(event)
	email := strings.ToLower(strings.TrimSpace(asString(body["email"])))
	password := asString(body["password"])
	if !strings.Contains(email, "@") || password == "" {
		return errorResp(400, "invalid_request", "Email and password are required", origin)
	}
	service := safeService(asString(body["service"]))
	lookup, err := rpcMap(routeRW, "auth_password_identity_get", map[string]any{"p_email": email})
	if err != nil || !verifyPassword(password, asString(lookup["passwordHash"])) {
		if userID := asString(lookup["userId"]); userID != "" {
			_, _ = rpcMap(routeRW, "auth_password_record_failure", map[string]any{
				"p_user_id":    userID,
				"p_service":    service,
				"p_ip":         clientIP(event),
				"p_user_agent": event.GetHeaderString("User-Agent"),
			})
		}
		return errorResp(401, "invalid_credentials", "Invalid email or password", origin)
	}
	sess := newSessionEnvelope()
	out, err := rpcMap(routeRW, "auth_password_login_verified", map[string]any{
		"p_user_id":            lookup["userId"],
		"p_service":            service,
		"p_session_token_hash": sess.TokenHash,
		"p_session_expires_at": sess.ExpiresAt.Format(time.RFC3339),
		"p_device_key":         deviceKey(event),
		"p_user_agent":         event.GetHeaderString("User-Agent"),
		"p_ip":                 clientIP(event),
	})
	if err != nil {
		return errorResp(401, "invalid_credentials", "Invalid email or password", origin)
	}
	id, err := identityFromMap(out)
	if err != nil {
		return errorResp(500, "identity_failed", err.Error(), origin)
	}
	return jsonResp(200, map[string]any{"identity": id}, origin, sessionCookie(sess.Token, sess.ExpiresAt))
}

type oidcLoginProvider struct{ config oidcProviderConfig }

func (p oidcLoginProvider) Name() string { return p.config.Name }

func (p oidcLoginProvider) StartLogin(event nuclio.Event, service, returnTo string) nuclio.Response {
	origin := originOf(event)
	if err := p.config.validate(); err != nil {
		return errorResp(503, "oidc_not_configured", err.Error(), origin)
	}
	now := time.Now()
	st := oauthState{
		State:       randomToken(24),
		Nonce:       randomToken(24),
		Verifier:    randomToken(48),
		Provider:    p.Name(),
		Service:     service,
		ReturnTo:    returnTo,
		RedirectURI: callbackURL(event, p.Name()),
		CreatedAt:   now,
		ExpiresAt:   now.Add(stateTTL),
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	discovered, err := oidc.NewProvider(ctx, p.config.Issuer)
	if err != nil {
		return errorResp(503, "oidc_discovery_failed", err.Error(), origin)
	}
	conf := p.oauthConfig(discovered, st.RedirectURI)
	challenge := sha256.Sum256([]byte(st.Verifier))
	authURL := conf.AuthCodeURL(st.State,
		oauth2.SetAuthURLParam("nonce", st.Nonce),
		oauth2.SetAuthURLParam("code_challenge", b64(challenge[:])),
		oauth2.SetAuthURLParam("code_challenge_method", "S256"),
	)
	stateCookie := cookieHeader(stateCookieName, encodeSigned(st), st.ExpiresAt, int(time.Until(st.ExpiresAt).Seconds()))
	if p.Name() == "apple" {
		authURL += "&response_mode=form_post"
		stateCookie = strings.Replace(stateCookie, "SameSite=Lax", "SameSite=None", 1)
	}
	return redirectResp(authURL, stateCookie)
}

func (p oidcLoginProvider) HandleCallback(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	if err := p.config.validate(); err != nil {
		return errorResp(503, "oidc_not_configured", err.Error(), origin)
	}
	q := query(event)
	if p.Name() == "apple" && strings.EqualFold(event.GetMethod(), "POST") {
		posted, err := url.ParseQuery(string(event.GetBody()))
		if err != nil || len(event.GetBody()) > 16384 {
			return errorResp(400, "invalid_callback", "Apple callback is invalid", origin)
		}
		q = posted
	}
	var st oauthState
	if err := decodeSigned(readCookie(event.GetHeaderString("Cookie"), stateCookieName), &st); err != nil {
		return errorResp(400, "invalid_state", "OAuth state cookie is invalid or expired", origin)
	}
	if st.Provider != p.Name() || time.Now().After(st.ExpiresAt) || q.Get("state") == "" || q.Get("state") != st.State {
		return errorResp(400, "invalid_state", "OAuth state mismatch", origin)
	}
	if errMsg := q.Get("error"); errMsg != "" {
		return errorResp(400, "oauth_error", errMsg, origin)
	}
	code := q.Get("code")
	if code == "" {
		return errorResp(400, "missing_code", "OAuth callback missing code", origin)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	discovered, err := oidc.NewProvider(ctx, p.config.Issuer)
	if err != nil {
		return errorResp(503, "oidc_discovery_failed", err.Error(), origin)
	}
	conf := p.oauthConfig(discovered, st.RedirectURI)
	token, err := conf.Exchange(ctx, code, oauth2.SetAuthURLParam("code_verifier", st.Verifier))
	if err != nil {
		return errorResp(502, "token_exchange_failed", err.Error(), origin)
	}
	rawIDToken, ok := token.Extra("id_token").(string)
	if !ok || rawIDToken == "" {
		return errorResp(502, "id_token_missing", "OIDC token response did not include id_token", origin)
	}
	verifier := discovered.Verifier(&oidc.Config{ClientID: p.config.ClientID})
	idToken, err := verifier.Verify(ctx, rawIDToken)
	if err != nil {
		return errorResp(401, "id_token_invalid", err.Error(), origin)
	}
	var claims map[string]any
	if err := idToken.Claims(&claims); err != nil {
		return errorResp(401, "id_token_invalid", err.Error(), origin)
	}
	if st.Nonce != "" && asString(claims["nonce"]) != st.Nonce {
		return errorResp(401, "nonce_mismatch", "OIDC nonce mismatch", origin)
	}
	sess := newSessionEnvelope()
	payload := map[string]any{
		"p_provider":           p.Name(),
		"p_external_subject":   asString(claims["sub"]),
		"p_external_issuer":    idToken.Issuer,
		"p_email":              strings.ToLower(asString(claims["email"])),
		"p_email_verified":     asBool(claims["email_verified"]),
		"p_name":               asString(claims["name"]),
		"p_avatar_url":         asString(claims["picture"]),
		"p_groups":             groupsFromClaims(claims),
		"p_service":            st.Service,
		"p_session_token_hash": sess.TokenHash,
		"p_session_expires_at": sess.ExpiresAt.Format(time.RFC3339),
		"p_device_key":         deviceKey(event),
		"p_user_agent":         event.GetHeaderString("User-Agent"),
		"p_ip":                 clientIP(event),
	}
	out, err := rpcMap(routeRW, "auth_identity_upsert_context", withOIDCContext(payload, claims))
	if err != nil {
		return errorResp(500, "identity_upsert_failed", err.Error(), origin)
	}
	if _, err := identityFromMap(out); err != nil {
		return errorResp(500, "identity_failed", err.Error(), origin)
	}
	target := st.ReturnTo
	if strings.HasPrefix(target, "/") {
		u := requestURL(event)
		target = u.Scheme + "://" + u.Host + target
	}
	return redirectResp(target, sessionCookie(sess.Token, sess.ExpiresAt), clearCookie(stateCookieName))
}

func (p oidcLoginProvider) oauthConfig(discovered *oidc.Provider, redirectURI string) *oauth2.Config {
	scopes := p.config.Scopes
	if len(scopes) == 0 {
		scopes = []string{oidc.ScopeOpenID, "email", "profile"}
	}
	return &oauth2.Config{
		ClientID:     p.config.ClientID,
		ClientSecret: p.config.ClientSecret,
		RedirectURL:  redirectURI,
		Scopes:       scopes,
		Endpoint:     discovered.Endpoint(),
	}
}

func (cfg oidcProviderConfig) validate() error {
	if strings.TrimSpace(cfg.Name) == "" {
		return errors.New("OIDC provider is not configured")
	}
	if strings.TrimSpace(cfg.Issuer) == "" || strings.TrimSpace(cfg.ClientID) == "" || strings.TrimSpace(cfg.ClientSecret) == "" {
		return fmt.Errorf("%s OIDC issuer, client id, and client secret are required", cfg.Name)
	}
	return nil
}

func oidcConfigFor(name string) oidcProviderConfig {
	name = strings.ToLower(strings.TrimSpace(name))
	if name == "google_oidc" {
		name = "google"
	}
	if name == "passkey" || name == "webauthn" {
		name = "authentik"
	}
	switch name {
	case "google":
		return oidcProviderConfig{
			Name:         "google",
			Issuer:       "https://accounts.google.com",
			ClientID:     googleClientID,
			ClientSecret: googleClientSecret,
			Scopes:       []string{oidc.ScopeOpenID, "email", "profile"},
		}
	case "apple":
		return oidcProviderConfig{
			Name: "apple", Issuer: "https://appleid.apple.com",
			ClientID: firstEnv("APPLE_OIDC_CLIENT_ID"), ClientSecret: firstEnv("APPLE_OIDC_CLIENT_SECRET"),
			Scopes: []string{"name", "email"},
		}
	case "authentik":
		return oidcProviderConfig{
			Name:         "authentik",
			Issuer:       firstEnv("AUTHENTIK_OIDC_ISSUER", "AUTH_OIDC_AUTHENTIK_ISSUER"),
			ClientID:     firstEnv("AUTHENTIK_OIDC_CLIENT_ID", "AUTH_OIDC_AUTHENTIK_CLIENT_ID"),
			ClientSecret: firstEnv("AUTHENTIK_OIDC_CLIENT_SECRET", "AUTH_OIDC_AUTHENTIK_CLIENT_SECRET"),
			Scopes:       scopesEnv("AUTHENTIK_OIDC_SCOPES", []string{oidc.ScopeOpenID, "email", "profile", "groups"}),
		}
	case "dex":
		return oidcProviderConfig{
			Name:         "dex",
			Issuer:       firstEnv("DEX_OIDC_ISSUER", "AUTH_OIDC_DEX_ISSUER"),
			ClientID:     firstEnv("DEX_OIDC_CLIENT_ID", "AUTH_OIDC_DEX_CLIENT_ID"),
			ClientSecret: firstEnv("DEX_OIDC_CLIENT_SECRET", "AUTH_OIDC_DEX_CLIENT_SECRET"),
			Scopes:       scopesEnv("DEX_OIDC_SCOPES", []string{oidc.ScopeOpenID, "email", "profile", "groups"}),
		}
	default:
		prefix := "AUTH_OIDC_" + strings.ToUpper(strings.NewReplacer("-", "_", ".", "_").Replace(name)) + "_"
		if firstEnv(prefix+"ISSUER") == "" {
			return oidcProviderConfig{}
		}
		return oidcProviderConfig{
			Name:         name,
			Issuer:       firstEnv(prefix + "ISSUER"),
			ClientID:     firstEnv(prefix + "CLIENT_ID"),
			ClientSecret: firstEnv(prefix + "CLIENT_SECRET"),
			Scopes:       scopesEnv(prefix+"SCOPES", []string{oidc.ScopeOpenID, "email", "profile", "groups"}),
		}
	}
}

func scopesEnv(key string, fallback []string) []string {
	raw := strings.TrimSpace(env(key, ""))
	if raw == "" {
		return fallback
	}
	out := []string{}
	for _, item := range strings.FieldsFunc(raw, func(r rune) bool { return r == ',' || r == ';' || r == ' ' }) {
		if item = strings.TrimSpace(item); item != "" {
			out = append(out, item)
		}
	}
	if len(out) == 0 {
		return fallback
	}
	return out
}

func groupsFromClaims(claims map[string]any) []string {
	for _, key := range []string{"groups", "group", "roles"} {
		if groups := stringArray(claims[key]); len(groups) > 0 {
			return groups
		}
	}
	return []string{}
}

func withOIDCContext(payload map[string]any, claims map[string]any) map[string]any {
	out := map[string]any{}
	for key, value := range payload {
		out[key] = value
	}
	out["p_raw_claims"] = claims
	out["p_auth_methods"] = stringArray(firstNonNil(claims["amr"], claims["auth_methods"]))
	out["p_assurance_level"] = firstNonEmpty(asString(claims["acr"]), asString(claims["authentik_assurance_level"]))
	out["p_identity_context"] = map[string]any{
		"auth_time": asString(claims["auth_time"]),
	}
	return out
}

func firstNonNil(values ...any) any {
	for _, value := range values {
		if value != nil {
			return value
		}
	}
	return nil
}

func startLogin(event nuclio.Event) nuclio.Response {
	q := query(event)
	providerName := q.Get("provider")
	if strings.TrimSpace(providerName) == "" {
		return emailOTPStartPage(event, safeService(q.Get("service")), safeReturnTo(q.Get("return_to")))
	}
	p := providerFor(providerName)
	if p == nil {
		return errorResp(400, "unknown_provider", fmt.Sprintf("Unknown provider %q", providerName), originOf(event))
	}
	return p.StartLogin(event, safeService(q.Get("service")), safeReturnTo(q.Get("return_to")))
}

func emailOTPStartPage(event nuclio.Event, service, returnTo string) nuclio.Response {
	path := strings.Split(event.GetPath(), "?")[0]
	basePath := "/auth"
	if strings.HasPrefix(path, "/api/auth") {
		basePath = "/api/auth"
	}
	payload, _ := json.Marshal(map[string]string{
		"basePath": basePath,
		"service":  service,
		"returnTo": returnTo,
	})
	body := `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>RE8CH 登录</title>
  <style>
    :root { color-scheme: light; font-family: Inter, ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
    body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: #f5f7fb; color: #111827; }
    main { width: min(440px, calc(100vw - 32px)); background: #fff; border: 1px solid #d9dee8; border-radius: 8px; padding: 24px; box-shadow: 0 12px 32px rgba(17, 24, 39, .08); }
    h1 { margin: 0 0 6px; font-size: 22px; line-height: 1.2; }
    p { margin: 0 0 16px; color: #4b5563; line-height: 1.5; }
    label { display: block; margin: 14px 0 6px; font-size: 13px; font-weight: 650; color: #374151; }
    input { width: 100%; box-sizing: border-box; border: 1px solid #cfd6e4; border-radius: 6px; padding: 11px 12px; font: inherit; }
    button { width: 100%; border: 0; border-radius: 6px; background: #111827; color: #fff; font: inherit; font-weight: 700; padding: 11px 14px; margin-top: 14px; cursor: pointer; }
    button.secondary { background: #eef2f7; color: #111827; }
    button:disabled { opacity: .55; cursor: wait; }
    .tabs { display: grid; grid-template-columns: repeat(3, 1fr); gap: 8px; margin: 18px 0 4px; }
    .tab { margin: 0; background: #eef2f7; color: #111827; border: 1px solid #d9dee8; }
    .tab.active { background: #111827; color: #fff; border-color: #111827; }
    .account { border: 1px solid #d9dee8; border-radius: 6px; background: #f9fafb; padding: 10px 12px; margin: 12px 0 4px; font-size: 13px; color: #374151; }
    .account strong { display: block; color: #111827; font-size: 14px; margin-bottom: 2px; }
    .status { min-height: 22px; margin-top: 12px; font-size: 13px; color: #4b5563; }
    .error { color: #b42318; }
    .hidden { display: none; }
  </style>
</head>
<body>
  <main>
    <h1 id="title">登录 RE8CH</h1>
    <p id="intro">使用 GitHub、Google、Apple 或手机号登录。</p>
    <div id="account" class="account hidden"></div>
    <div id="social-login">
      <button class="secondary" id="github-login" type="button">继续使用 GitHub</button>
      <button class="secondary" id="google-login" type="button">继续使用 Google</button>
      <button class="secondary" id="apple-login" type="button">继续使用 Apple</button>
    </div>
    <div class="tabs" role="tablist" aria-label="登录方式">
      <button id="tab-password" class="tab active" type="button">密码登录</button>
      <button id="tab-email" class="tab" type="button">邮箱验证码</button>
      <button id="tab-phone" class="tab" type="button">手机验证码</button>
    </div>
    <form id="password-form">
      <label for="password-email">邮箱</label>
      <input id="password-email" name="email" type="email" autocomplete="email" required autofocus>
      <label id="password-name-label" class="hidden" for="password-name">姓名</label>
      <input id="password-name" class="hidden" name="name" autocomplete="name">
      <label for="password">密码</label>
      <input id="password" name="password" type="password" autocomplete="current-password" required minlength="8">
      <button id="password-login" type="submit">登录</button>
      <button class="secondary" id="password-mode" type="button">创建共享密码</button>
    </form>
    <form id="start-form" class="hidden">
      <label id="target-label" for="target">邮箱</label>
      <input id="email" name="email" type="email" autocomplete="email">
      <input id="phone" name="phone" class="hidden" type="tel" inputmode="tel" autocomplete="tel">
      <button id="send" type="submit">发送验证码</button>
    </form>
    <form id="code-form" class="hidden">
      <label for="code">验证码</label>
      <input id="code" name="code" inputmode="numeric" autocomplete="one-time-code" pattern="[0-9]{6}" required>
      <button id="verify" type="submit">登录</button>
      <button class="secondary" id="change" type="button">更换登录方式</button>
    </form>
    <div class="status" id="status"></div>
  </main>
  <script>
    const cfg = ` + string(payload) + `;
    for (const provider of ['github', 'google', 'apple']) {
      document.getElementById(provider + '-login').onclick = () => {
        const next = new URL(cfg.basePath + '/start', location.origin);
        next.searchParams.set('provider', provider);
        next.searchParams.set('service', cfg.service);
        next.searchParams.set('return_to', cfg.returnTo);
        location.assign(next.toString());
      };
    }
    if (location.pathname.startsWith('/api/auth')) cfg.basePath = '/api/auth';
    else if (location.pathname.startsWith('/auth')) cfg.basePath = '/auth';
    if (location.hash && cfg.returnTo && !cfg.returnTo.includes('#')) cfg.returnTo += location.hash;
    const passwordForm = document.getElementById('password-form');
    const startForm = document.getElementById('start-form');
    const codeForm = document.getElementById('code-form');
    const statusEl = document.getElementById('status');
    const titleEl = document.getElementById('title');
    const introEl = document.getElementById('intro');
    const accountEl = document.getElementById('account');
    const targetLabel = document.getElementById('target-label');
    const passwordEmailEl = document.getElementById('password-email');
    const passwordNameLabel = document.getElementById('password-name-label');
    const passwordNameEl = document.getElementById('password-name');
    const passwordEl = document.getElementById('password');
    const passwordLoginBtn = document.getElementById('password-login');
    const passwordModeBtn = document.getElementById('password-mode');
    const emailEl = document.getElementById('email');
    const phoneEl = document.getElementById('phone');
    const codeEl = document.getElementById('code');
    const sendBtn = document.getElementById('send');
    const verifyBtn = document.getElementById('verify');
    const tabPassword = document.getElementById('tab-password');
    const tabEmail = document.getElementById('tab-email');
    const tabPhone = document.getElementById('tab-phone');
    let mode = 'password';
    let target = '';
    let relogin = false;
    let passwordRegister = false;
    function status(text, isError) {
      statusEl.textContent = text || '';
      statusEl.className = isError ? 'status error' : 'status';
    }
    function labelOfIdentity(identity) {
      return identity?.email || identity?.phone || identity?.name || identity?.subject || '';
    }
    function applyRelogin(identity) {
      if (!identity) return;
      relogin = true;
      titleEl.textContent = '重新登录 RE8CH';
      introEl.textContent = '当前已有登录会话。继续操作会用新的验证码刷新会话。';
      accountEl.innerHTML = '<strong>当前账号</strong>' + labelOfIdentity(identity);
      accountEl.classList.remove('hidden');
      passwordLoginBtn.textContent = '重新登录';
      sendBtn.textContent = '发送重新登录验证码';
      verifyBtn.textContent = '重新登录';
    }
    function setMode(next) {
      mode = next;
      codeForm.classList.add('hidden');
      const isPassword = mode === 'password';
      passwordForm.classList.toggle('hidden', !isPassword);
      startForm.classList.toggle('hidden', isPassword);
      codeEl.value = '';
      status('');
      const isPhone = mode === 'phone';
      tabPassword.classList.toggle('active', isPassword);
      tabEmail.classList.toggle('active', mode === 'email');
      tabPhone.classList.toggle('active', isPhone);
      targetLabel.textContent = isPhone ? '手机号' : '邮箱';
      emailEl.classList.toggle('hidden', isPhone);
      phoneEl.classList.toggle('hidden', !isPhone);
      emailEl.required = mode === 'email';
      phoneEl.required = isPhone;
      passwordEmailEl.required = isPassword;
      passwordEl.required = isPassword;
      if (isPassword) {
        passwordEmailEl.focus();
      } else if (isPhone) {
        phoneEl.focus();
      } else {
        emailEl.focus();
      }
    }
    function setPasswordRegister(next) {
      passwordRegister = next;
      passwordNameLabel.classList.toggle('hidden', !next);
      passwordNameEl.classList.toggle('hidden', !next);
      passwordNameEl.required = next;
      passwordEl.autocomplete = next ? 'new-password' : 'current-password';
      passwordLoginBtn.textContent = next ? '创建并登录' : (relogin ? '重新登录' : '登录');
      passwordModeBtn.textContent = next ? '使用已有密码登录' : '创建共享密码';
      status('');
    }
    async function post(path, body) {
      const res = await fetch(cfg.basePath + path, {
        method: 'POST',
        headers: {'Content-Type': 'application/json'},
        credentials: 'include',
        body: JSON.stringify(body)
      });
      const data = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(data.error?.message || data.error?.code || 'Request failed');
      return data;
    }
    async function refreshIdentity() {
      try {
        const res = await fetch(cfg.basePath + '/me', {credentials: 'include', cache: 'no-store'});
        const data = await res.json().catch(() => ({}));
        if (data.identity) applyRelogin(data.identity);
      } catch (_) {}
    }
    function encodeIdentity(identity) {
      try {
        const raw = JSON.stringify(identity);
        return btoa(unescape(encodeURIComponent(raw))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
      } catch (_) {
        return '';
      }
    }
    function returnUrl(identity) {
      const fallback = cfg.returnTo || '/';
      if (!identity || !identity.subject) return fallback;
      const encoded = encodeIdentity(identity);
      if (!encoded) return fallback;
      try {
        const target = new URL(fallback, location.href);
        target.searchParams.set('re8ch_identity', encoded);
        return target.href;
      } catch (_) {
        return fallback;
      }
    }
    tabPassword.addEventListener('click', () => setMode('password'));
    tabEmail.addEventListener('click', () => setMode('email'));
    tabPhone.addEventListener('click', () => setMode('phone'));
    passwordModeBtn.addEventListener('click', () => setPasswordRegister(!passwordRegister));
    passwordForm.addEventListener('submit', async (event) => {
      event.preventDefault();
      passwordLoginBtn.disabled = true;
      status(passwordRegister ? '正在创建共享密码...' : (relogin ? '正在重新登录...' : '正在登录...'));
      try {
        let data = await post(passwordRegister ? '/password/register' : '/password/login', {
          email: passwordEmailEl.value.trim(),
          password: passwordEl.value,
          name: passwordNameEl.value.trim(),
          service: cfg.service
        });
        if (passwordRegister) {
          data = await post('/password/login', {
            email: passwordEmailEl.value.trim(),
            password: passwordEl.value,
            service: cfg.service
          });
        }
        if (data.identity) {
          try {
            localStorage.setItem('re8ch.auth.identity.v1', JSON.stringify({
              identity: data.identity,
              cachedAt: new Date().toISOString(),
              expiresAt: data.identity.expiresAt || ''
            }));
          } catch (_) {}
        }
        location.href = returnUrl(data.identity);
      } catch (err) {
        status(err.message, true);
      } finally {
        passwordLoginBtn.disabled = false;
      }
    });
    startForm.addEventListener('submit', async (event) => {
      event.preventDefault();
      target = mode === 'phone' ? phoneEl.value.trim() : emailEl.value.trim();
      sendBtn.disabled = true;
      status(relogin ? '正在发送重新登录验证码...' : '正在发送验证码...');
      try {
        if (mode === 'phone') {
          await post('/phone/start', {phone: target, service: cfg.service, returnTo: cfg.returnTo});
        } else {
          await post('/otp/start', {email: target, service: cfg.service, returnTo: cfg.returnTo});
        }
        startForm.classList.add('hidden');
        codeForm.classList.remove('hidden');
        codeEl.focus();
        status(mode === 'phone' ? '验证码已发送到手机。' : '验证码已发送到邮箱。');
      } catch (err) {
        status(err.message, true);
      } finally {
        sendBtn.disabled = false;
      }
    });
    codeForm.addEventListener('submit', async (event) => {
      event.preventDefault();
      verifyBtn.disabled = true;
      status(relogin ? '正在重新登录...' : '正在登录...');
      try {
        const data = mode === 'phone'
          ? await post('/phone/verify', {phone: target, code: codeEl.value.trim(), service: cfg.service})
          : await post('/otp/verify', {email: target, code: codeEl.value.trim(), service: cfg.service});
        if (data.identity) {
          try {
            localStorage.setItem('re8ch.auth.identity.v1', JSON.stringify({
              identity: data.identity,
              cachedAt: new Date().toISOString(),
              expiresAt: data.identity.expiresAt || ''
            }));
          } catch (_) {}
        }
        location.href = returnUrl(data.identity);
      } catch (err) {
        status(err.message, true);
      } finally {
        verifyBtn.disabled = false;
      }
    });
    document.getElementById('change').addEventListener('click', () => {
      codeForm.classList.add('hidden');
      startForm.classList.remove('hidden');
      codeEl.value = '';
      status('');
      if (mode === 'phone') phoneEl.focus();
      else emailEl.focus();
    });
    refreshIdentity();
  </script>
</body>
</html>`
	return htmlResp(200, body, originOf(event))
}

func handleProviderCallback(event nuclio.Event, providerName string) nuclio.Response {
	p := providerFor(providerName)
	if p == nil {
		return errorResp(400, "unknown_provider", fmt.Sprintf("Unknown provider %q", providerName), originOf(event))
	}
	return p.HandleCallback(event)
}

func ensureProviderName(path string) (string, error) {
	providerName := strings.Trim(strings.TrimPrefix(path, "/callback"), "/")
	if providerName == "" {
		return "", errors.New("missing provider")
	}
	return providerName, nil
}
