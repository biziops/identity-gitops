package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

const (
	v2StateName   = "re8ch_v2_pkce"
	v2AccessName  = "re8ch_v2_access"
	v2RefreshName = "re8ch_v2_refresh"
)

type v2LoginState struct {
	Verifier  string    `json:"verifier"`
	ReturnTo  string    `json:"returnTo"`
	Provider  string    `json:"provider"`
	LinkUser  string    `json:"linkUser,omitempty"`
	ExpiresAt time.Time `json:"expiresAt"`
}

type v2TokenResponse struct {
	AccessToken  string `json:"access_token"`
	RefreshToken string `json:"refresh_token"`
	ExpiresIn    int    `json:"expires_in"`
}

func v2Cookie(name, value string, seconds int) string {
	return (&http.Cookie{Name: name, Value: value, Path: "/auth/v2", HttpOnly: true,
		Secure: true, SameSite: http.SameSiteLaxMode, MaxAge: seconds}).String()
}

func v2ReturnTo(raw string) (string, error) {
	if raw == "" {
		return "https://auth.re8ch.com", nil
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.Host == "" || u.User != nil || u.Fragment != "" {
		return "", errors.New("return URL is invalid")
	}
	for _, allowed := range strings.Split(env("IDENTITY_V2_RETURN_ORIGINS", "https://auth.re8ch.com,https://re8ch.com,https://api.re8ch.com"), ",") {
		if u.Scheme+"://"+u.Host == strings.TrimSpace(allowed) {
			return u.String(), nil
		}
	}
	return "", errors.New("return origin is not registered")
}

func v2Start(event nuclio.Event, provider string) nuclio.Response {
	if provider != "google" && provider != "apple" {
		return errorResp(404, "unknown_provider", "Provider is not available", originOf(event))
	}
	q := query(event)
	returnTo, err := v2ReturnTo(q.Get("return_to"))
	if err != nil {
		return errorResp(400, "invalid_return_to", err.Error(), originOf(event))
	}
	state := v2LoginState{Verifier: randomToken(48), ReturnTo: returnTo,
		Provider: provider, ExpiresAt: time.Now().Add(10 * time.Minute)}
	path := "/authorize"
	if q.Get("mode") == "link" {
		auth, err := v2Bearer(event)
		if err != nil {
			return errorResp(401, "unauthorized", "GoTrue session required for binding", originOf(event))
		}
		var user struct {
			ID string `json:"id"`
		}
		if v2GetJSON(identityAuthBackendURL()+"/user", auth, &user) != nil || user.ID == "" {
			return errorResp(401, "unauthorized", "GoTrue session is not valid", originOf(event))
		}
		state.LinkUser = user.ID
		path = "/user/identities/authorize"
	} else if q.Get("mode") != "" && q.Get("mode") != "login" {
		return errorResp(400, "invalid_mode", "Login mode is invalid", originOf(event))
	}
	challenge := sha256.Sum256([]byte(state.Verifier))
	params := url.Values{"provider": {provider}, "redirect_to": {"https://api.re8ch.com/auth/v2/callback"},
		"code_challenge": {b64(challenge[:])}, "code_challenge_method": {"s256"}}
	authorizeURL := identityAuthURL + path + "?" + params.Encode()
	if state.LinkUser != "" {
		auth, _ := v2Bearer(event)
		req, _ := http.NewRequest(http.MethodGet, authorizeURL, nil)
		req.Header.Set("Authorization", auth)
		client := *httpClient
		client.CheckRedirect = func(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse }
		resp, err := client.Do(req)
		if err != nil || resp.StatusCode != http.StatusFound || resp.Header.Get("Location") == "" {
			if resp != nil {
				resp.Body.Close()
			}
			return errorResp(502, "link_start_failed", "Identity binding could not start", originOf(event))
		}
		authorizeURL = resp.Header.Get("Location")
		resp.Body.Close()
	}
	return redirectResp(authorizeURL, v2Cookie(v2StateName, encodeSigned(state), 600))
}

func v2Exchange(grantType string, payload any) (v2TokenResponse, error) {
	body, _ := json.Marshal(payload)
	req, err := http.NewRequest(http.MethodPost, identityAuthBackendURL()+"/token?grant_type="+grantType, bytes.NewReader(body))
	if err != nil {
		return v2TokenResponse{}, err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return v2TokenResponse{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return v2TokenResponse{}, errors.New("GoTrue token exchange failed")
	}
	var token v2TokenResponse
	if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&token); err != nil {
		return token, err
	}
	if token.AccessToken == "" || token.RefreshToken == "" || token.ExpiresIn <= 0 {
		return token, errors.New("GoTrue token response is incomplete")
	}
	return token, nil
}

func v2SessionCookies(token v2TokenResponse) []string {
	return []string{v2Cookie(v2AccessName, token.AccessToken, token.ExpiresIn),
		v2Cookie(v2RefreshName, token.RefreshToken, int((30 * 24 * time.Hour).Seconds()))}
}

func v2Callback(event nuclio.Event) nuclio.Response {
	var state v2LoginState
	if decodeSigned(readCookie(event.GetHeaderString("Cookie"), v2StateName), &state) != nil ||
		state.Verifier == "" || time.Now().After(state.ExpiresAt) {
		return errorResp(400, "invalid_state", "Login state expired", originOf(event))
	}
	code := query(event).Get("code")
	if code == "" {
		return errorResp(400, "missing_code", "Identity callback has no code", originOf(event))
	}
	token, err := v2Exchange("pkce", map[string]string{"auth_code": code, "code_verifier": state.Verifier})
	if err != nil {
		return errorResp(401, "token_exchange_failed", "Identity login failed", originOf(event))
	}
	var user struct {
		ID string `json:"id"`
	}
	if v2GetJSON(identityAuthBackendURL()+"/user", "Bearer "+token.AccessToken, &user) != nil || user.ID == "" ||
		(state.LinkUser != "" && state.LinkUser != user.ID) {
		return errorResp(401, "identity_mismatch", "Identity binding changed the user", originOf(event))
	}
	cookies := append(v2SessionCookies(token), v2Cookie(v2StateName, "", -1))
	return redirectResp(state.ReturnTo, cookies...)
}

func v2Refresh(event nuclio.Event) nuclio.Response {
	refresh := readCookie(event.GetHeaderString("Cookie"), v2RefreshName)
	if refresh == "" {
		return errorResp(401, "unauthorized", "Refresh session required", originOf(event))
	}
	token, err := v2Exchange("refresh_token", map[string]string{"refresh_token": refresh})
	if err != nil {
		return errorResp(401, "refresh_failed", "Session could not be refreshed", originOf(event))
	}
	return jsonResp(200, map[string]any{"ok": true}, originOf(event), v2SessionCookies(token)...)
}

func v2Logout(event nuclio.Event) nuclio.Response {
	if auth, err := v2Bearer(event); err == nil {
		req, _ := http.NewRequest(http.MethodPost, identityAuthBackendURL()+"/logout", nil)
		req.Header.Set("Authorization", auth)
		if resp, err := httpClient.Do(req); err == nil {
			resp.Body.Close()
		}
	}
	return jsonResp(200, map[string]any{"ok": true}, originOf(event),
		v2Cookie(v2AccessName, "", -1), v2Cookie(v2RefreshName, "", -1), v2Cookie(v2StateName, "", -1))
}

// v2SessionHandoff lets the trusted User Hub continue its existing GoTrue
// account controls after the gateway completes server-side PKCE. Never expose
// these bearer tokens to other product origins.
func v2SessionHandoff(event nuclio.Event) nuclio.Response {
	const userHubOrigin = "https://auth.re8ch.com"
	if originOf(event) != userHubOrigin {
		return errorResp(403, "invalid_origin", "User Hub origin required", "")
	}
	access := readCookie(event.GetHeaderString("Cookie"), v2AccessName)
	refresh := readCookie(event.GetHeaderString("Cookie"), v2RefreshName)
	if access == "" || refresh == "" {
		return errorResp(401, "unauthorized", "GoTrue session required", userHubOrigin)
	}
	var user struct {
		ID string `json:"id"`
	}
	if v2GetJSON(identityAuthBackendURL()+"/user", "Bearer "+access, &user) != nil || user.ID == "" {
		return errorResp(401, "unauthorized", "GoTrue session is not valid", userHubOrigin)
	}
	return jsonResp(200, map[string]any{
		"access_token": access, "refresh_token": refresh, "expires_in": 300,
	}, userHubOrigin)
}
