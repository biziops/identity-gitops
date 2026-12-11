package main

import (
	"crypto/subtle"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

const metaStateCookie = "re8ch_v2_meta_state"

type metaLoginState struct {
	Provider  string    `json:"provider"`
	Nonce     string    `json:"nonce"`
	Link      bool      `json:"link,omitempty"`
	ReturnTo  string    `json:"returnTo,omitempty"`
	ExpiresAt time.Time `json:"expiresAt"`
}

func metaConfig(provider string) (id, secret, scope, callback string) {
	callback = "https://api.re8ch.com/auth/v2/platform/callback/" + provider
	switch provider {
	case "facebook":
		return env("META_FACEBOOK_APP_ID", ""), env("META_FACEBOOK_APP_SECRET", ""), "public_profile", callback
	case "instagram":
		return env("META_INSTAGRAM_APP_ID", ""), env("META_INSTAGRAM_APP_SECRET", ""), "instagram_business_basic", callback
	case "wechat":
		return env("WECHAT_WEB_APP_ID", ""), env("WECHAT_WEB_APP_SECRET", ""), "snsapi_login", callback
	case "tiktok":
		return env("TIKTOK_CLIENT_KEY", ""), env("TIKTOK_CLIENT_SECRET", ""), "user.info.basic", callback
	default:
		return "", "", "", ""
	}
}

// Expose only configuration readiness so User Hub can avoid offering a login
// flow whose platform credentials have not been installed yet.
func v2PlatformProviders(event nuclio.Event) nuclio.Response {
	providers := map[string]bool{}
	for _, provider := range []string{"wechat", "facebook", "instagram", "tiktok"} {
		id, secret, _, _ := metaConfig(provider)
		providers[provider] = id != "" && secret != ""
	}
	return jsonResp(200, map[string]any{"providers": providers}, originOf(event))
}

func v2MetaStart(event nuclio.Event, provider string) nuclio.Response {
	id, secret, scope, callback := metaConfig(provider)
	if callback == "" {
		return errorResp(404, "unknown_provider", "Provider is not available", originOf(event))
	}
	if id == "" || secret == "" {
		return errorResp(503, "provider_unavailable", "Provider is not configured", originOf(event))
	}
	returnTo, err := v2ReturnTo(query(event).Get("return_to"))
	if err != nil {
		return errorResp(400, "invalid_return_to", err.Error(), originOf(event))
	}
	if parsed, _ := url.Parse(returnTo); parsed == nil || parsed.Host != "auth.re8ch.com" {
		return errorResp(400, "invalid_return_to", "Platform login must return to User Hub", originOf(event))
	}
	state := metaLoginState{Provider: provider, Nonce: randomToken(32), Link: query(event).Get("intent") == "link", ReturnTo: returnTo, ExpiresAt: time.Now().Add(10 * time.Minute)}
	var authURL string
	if provider == "wechat" {
		q := url.Values{"appid": {id}, "redirect_uri": {callback}, "response_type": {"code"}, "state": {state.Nonce}, "scope": {scope}}
		authURL = "https://open.weixin.qq.com/connect/qrconnect?" + q.Encode() + "#wechat_redirect"
	} else if provider == "tiktok" {
		q := url.Values{"client_key": {id}, "redirect_uri": {callback}, "response_type": {"code"}, "state": {state.Nonce}, "scope": {scope}}
		authURL = "https://www.tiktok.com/v2/auth/authorize/?" + q.Encode()
	} else if provider == "facebook" {
		q := url.Values{"client_id": {id}, "redirect_uri": {callback}, "response_type": {"code"}, "state": {state.Nonce}, "scope": {scope}}
		authURL = "https://www.facebook.com/v25.0/dialog/oauth?" + q.Encode()
	} else {
		q := url.Values{"client_id": {id}, "redirect_uri": {callback}, "response_type": {"code"}, "state": {state.Nonce}, "scope": {scope}}
		authURL = "https://www.instagram.com/oauth/authorize?" + q.Encode()
	}
	return redirectResp(authURL, v2Cookie(metaStateCookie, encodeSigned(state), 600))
}

func v2MetaCallback(event nuclio.Event, provider string) nuclio.Response {
	var state metaLoginState
	if decodeSigned(readCookie(event.GetHeaderString("Cookie"), metaStateCookie), &state) != nil ||
		state.Provider != provider || time.Now().After(state.ExpiresAt) ||
		subtle.ConstantTimeCompare([]byte(state.Nonce), []byte(query(event).Get("state"))) != 1 {
		return errorResp(400, "invalid_state", "Login state expired or changed", originOf(event))
	}
	if query(event).Get("error") != "" {
		return errorResp(401, "provider_denied", "Platform authorization was denied", originOf(event))
	}
	code := query(event).Get("code")
	if code == "" {
		return errorResp(400, "missing_code", "Platform callback has no code", originOf(event))
	}
	subject, issuer, err := exchangeMetaCode(provider, code)
	if err != nil {
		return errorResp(401, "code_exchange_failed", "Platform login failed", originOf(event))
	}
	ticket := randomToken(32)
	userID, err := platformRPC("platform_identity_begin", map[string]any{"p_provider": provider, "p_issuer": issuer, "p_subject_hash": platformSubjectHash(subject), "p_ticket_hash": sha256Hex(ticket)})
	if err != nil {
		return errorResp(503, "identity_unavailable", "Identity service is unavailable", originOf(event))
	}
	clear := v2Cookie(metaStateCookie, "", -1)
	returnTo := state.ReturnTo
	if returnTo == "" {
		returnTo = "https://auth.re8ch.com/"
	}
	if userID == "" {
		return redirectResp(returnTo+"#platform_ticket="+url.QueryEscape(ticket), clear)
	}
	if state.Link {
		return errorResp(409, "identity_already_linked", "This platform identity is already linked to an account", originOf(event))
	}
	token, err := platformGoTrueSession(userID)
	if err != nil {
		return errorResp(503, "session_unavailable", "Identity session is unavailable", originOf(event))
	}
	return redirectResp(returnTo, append(v2SessionCookies(token), clear)...)
}

func exchangeMetaCode(provider, code string) (string, string, error) {
	id, secret, _, callback := metaConfig(provider)
	if id == "" || secret == "" {
		return "", "", errors.New("Meta provider not configured")
	}
	if provider == "wechat" {
		q := url.Values{"appid": {id}, "secret": {secret}, "code": {code}, "grant_type": {"authorization_code"}}
		req, _ := http.NewRequest(http.MethodGet, "https://api.weixin.qq.com/sns/oauth2/access_token?"+q.Encode(), nil)
		resp, err := httpClient.Do(req)
		if err != nil {
			return "", "", err
		}
		defer resp.Body.Close()
		var result struct {
			OpenID  string `json:"openid"`
			UnionID string `json:"unionid"`
			ErrCode int    `json:"errcode"`
		}
		if resp.StatusCode != http.StatusOK || json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&result) != nil || result.ErrCode != 0 || result.OpenID == "" {
			return "", "", errors.New("WeChat website login failed")
		}
		if result.UnionID != "" {
			return result.UnionID, "wechat-unionid", nil
		}
		return result.OpenID, "wechat-web:" + id, nil
	}
	if provider == "tiktok" {
		form := url.Values{"client_key": {id}, "client_secret": {secret}, "grant_type": {"authorization_code"}, "redirect_uri": {callback}, "code": {code}}
		req, _ := http.NewRequest(http.MethodPost, "https://open.tiktokapis.com/v2/oauth/token/", strings.NewReader(form.Encode()))
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		resp, err := httpClient.Do(req)
		if err != nil {
			return "", "", err
		}
		defer resp.Body.Close()
		var token struct {
			OpenID      string `json:"open_id"`
			AccessToken string `json:"access_token"`
		}
		if resp.StatusCode != http.StatusOK || json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&token) != nil || token.OpenID == "" || token.AccessToken == "" {
			return "", "", errors.New("TikTok token exchange failed")
		}
		return token.OpenID, "tiktok-app:" + id, nil
	}
	if provider == "facebook" {
		q := url.Values{"client_id": {id}, "client_secret": {secret}, "redirect_uri": {callback}, "code": {code}}
		req, _ := http.NewRequest(http.MethodGet, "https://graph.facebook.com/v25.0/oauth/access_token?"+q.Encode(), nil)
		resp, err := httpClient.Do(req)
		if err != nil {
			return "", "", err
		}
		defer resp.Body.Close()
		var token struct {
			AccessToken string `json:"access_token"`
		}
		if resp.StatusCode != 200 || json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&token) != nil || token.AccessToken == "" {
			return "", "", errors.New("Facebook token exchange failed")
		}
		req, _ = http.NewRequest(http.MethodGet, "https://graph.facebook.com/v25.0/me?fields=id", nil)
		req.Header.Set("Authorization", "Bearer "+token.AccessToken)
		resp2, err := httpClient.Do(req)
		if err != nil {
			return "", "", err
		}
		defer resp2.Body.Close()
		var user struct {
			ID string `json:"id"`
		}
		if resp2.StatusCode != 200 || json.NewDecoder(io.LimitReader(resp2.Body, 1<<20)).Decode(&user) != nil || user.ID == "" {
			return "", "", errors.New("Facebook user lookup failed")
		}
		return user.ID, "facebook-app:" + id, nil
	}
	form := url.Values{"client_id": {id}, "client_secret": {secret}, "grant_type": {"authorization_code"}, "redirect_uri": {callback}, "code": {code}}
	req, _ := http.NewRequest(http.MethodPost, "https://api.instagram.com/oauth/access_token", strings.NewReader(form.Encode()))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := httpClient.Do(req)
	if err != nil {
		return "", "", err
	}
	defer resp.Body.Close()
	var user struct {
		UserID      int64  `json:"user_id"`
		AccessToken string `json:"access_token"`
	}
	if resp.StatusCode != 200 || json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&user) != nil || user.UserID == 0 || user.AccessToken == "" {
		return "", "", errors.New("Instagram token exchange failed")
	}
	return strconv.FormatInt(user.UserID, 10), "instagram-app:" + id, nil
}
