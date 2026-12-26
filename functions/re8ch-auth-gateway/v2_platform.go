package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

// Platform codes are exchanged only on the server. A code that has not been
// linked returns a short-lived ticket, never a RE8CH session.
func v2PlatformCode(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	var input struct {
		Provider string `json:"provider"`
		Code     string `json:"code"`
	}
	if len(event.GetBody()) > 4096 || json.Unmarshal(event.GetBody(), &input) != nil ||
		len(input.Code) < 4 || len(input.Code) > 2048 {
		return errorResp(400, "invalid_request", "Platform login code is required", origin)
	}
	if input.Provider != "wechat" && input.Provider != "alipay" && input.Provider != "douyin" && input.Provider != "tiktok" {
		return errorResp(400, "unsupported_provider", "Platform is unavailable", origin)
	}
	if !platformOriginAllowed(origin, input.Provider) {
		return errorResp(403, "invalid_origin", "Platform origin is not registered", "")
	}
	subject, issuer, err := exchangePlatformCode(input.Provider, input.Code)
	if err != nil || subject == "" || issuer == "" {
		return errorResp(401, "code_exchange_failed", "Platform login failed", origin)
	}
	ticket := randomToken(32)
	userID, err := platformRPC("platform_identity_begin", map[string]any{
		"p_provider": input.Provider, "p_issuer": issuer,
		"p_subject_hash": platformSubjectHash(subject), "p_ticket_hash": sha256Hex(ticket),
	})
	if err != nil {
		return errorResp(503, "identity_unavailable", "Identity service is unavailable", origin)
	}
	if userID == "" {
		return jsonResp(200, map[string]any{"status": "link_required", "ticket": ticket, "expires_in": 300}, origin)
	}
	token, err := platformGoTrueSession(userID)
	if err != nil {
		return errorResp(503, "session_unavailable", "Identity session is unavailable", origin)
	}
	return jsonResp(200, map[string]any{"status": "signed_in", "session": token}, origin)
}

func platformSubjectHash(subject string) string {
	sum := sha256.Sum256([]byte(subject))
	return hex.EncodeToString(sum[:])
}

func exchangePlatformCode(provider, code string) (string, string, error) {
	if provider == "tiktok" {
		return exchangeTikTokMinisCode(code)
	}
	if provider == "wechat" {
		return exchangeWechatPlatformCode(code)
	}
	if provider == "douyin" {
		return exchangeDouyinCode(code)
	}
	return exchangeNativeCode(provider, code)
}

func platformOriginAllowed(origin, provider string) bool {
	if origin == "" {
		return true
	}
	if provider != "tiktok" {
		return false
	}
	for _, allowed := range strings.Split(env("IDENTITY_TIKTOK_MINIS_ORIGINS", ""), ",") {
		if origin == strings.TrimSpace(allowed) && origin != "" {
			return true
		}
	}
	return false
}

func exchangeTikTokMinisCode(code string) (string, string, error) {
	key, secret := env("TIKTOK_MINIS_CLIENT_KEY", ""), env("TIKTOK_MINIS_CLIENT_SECRET", "")
	if key == "" || secret == "" {
		return "", "", errors.New("TikTok Minis is not configured")
	}
	form := url.Values{"client_key": {key}, "client_secret": {secret}, "code": {code}, "grant_type": {"authorization_code"}}
	req, _ := http.NewRequest(http.MethodPost, "https://open.tiktokapis.com/v2/oauth/token/", strings.NewReader(form.Encode()))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := httpClient.Do(req)
	if err != nil {
		return "", "", err
	}
	defer resp.Body.Close()
	var result struct {
		OpenID string `json:"open_id"`
		Error  string `json:"error"`
	}
	if resp.StatusCode != 200 || json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&result) != nil || result.OpenID == "" || result.Error != "" {
		return "", "", errors.New("TikTok rejected login code")
	}
	return result.OpenID, "tiktok-minis:" + key, nil
}

func exchangeWechatPlatformCode(code string) (string, string, error) {
	appID, secret := env("WECHAT_MINI_APP_ID", ""), env("WECHAT_MINI_APP_SECRET", "")
	if appID == "" || secret == "" {
		return "", "", errors.New("WeChat mini program is not configured")
	}
	query := url.Values{"appid": {appID}, "secret": {secret}, "js_code": {code}, "grant_type": {"authorization_code"}}
	req, _ := http.NewRequest(http.MethodGet, "https://api.weixin.qq.com/sns/jscode2session?"+query.Encode(), nil)
	resp, err := httpClient.Do(req)
	if err != nil {
		return "", "", err
	}
	defer resp.Body.Close()
	var result struct {
		ErrCode int    `json:"errcode"`
		OpenID  string `json:"openid"`
		UnionID string `json:"unionid"`
	}
	if resp.StatusCode != 200 || json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&result) != nil ||
		result.ErrCode != 0 || result.OpenID == "" {
		return "", "", errors.New("WeChat rejected login code")
	}
	if result.UnionID != "" {
		return result.UnionID, "wechat-unionid", nil
	}
	return result.OpenID, "wechat-mini:" + appID, nil
}

func exchangeDouyinCode(code string) (string, string, error) {
	appID, secret := env("DOUYIN_MINI_APP_ID", ""), env("DOUYIN_MINI_APP_SECRET", "")
	if appID == "" || secret == "" {
		return "", "", errors.New("Douyin mini program is not configured")
	}
	content, _ := json.Marshal(map[string]string{"appid": appID, "secret": secret, "code": code})
	req, _ := http.NewRequest(http.MethodPost, "https://developer.toutiao.com/api/apps/v2/jscode2session", bytes.NewReader(content))
	req.Header.Set("Content-Type", "application/json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return "", "", err
	}
	defer resp.Body.Close()
	var result struct {
		ErrNo int `json:"err_no"`
		Data  struct {
			OpenID string `json:"openid"`
		} `json:"data"`
	}
	if resp.StatusCode != 200 || json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&result) != nil ||
		result.ErrNo != 0 || result.Data.OpenID == "" {
		return "", "", errors.New("Douyin rejected login code")
	}
	return result.Data.OpenID, "douyin-mini:" + appID, nil
}

func platformRPC(name string, payload any) (string, error) {
	body, _ := json.Marshal(payload)
	req, err := http.NewRequest(http.MethodPost, identityRWURL+"/rpc/"+name, bytes.NewReader(body))
	if err != nil {
		return "", err
	}
	req.Header.Set("Authorization", identityServiceAuth())
	req.Header.Set("Content-Type", "application/json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return "", errors.New("identity RPC rejected request")
	}
	var id *string
	if err := json.NewDecoder(io.LimitReader(resp.Body, 4096)).Decode(&id); err != nil {
		return "", err
	}
	if id == nil {
		return "", nil
	}
	return *id, nil
}

func platformTicketValid(ticketHash string) bool {
	body, _ := json.Marshal(map[string]string{"p_ticket_hash": ticketHash})
	req, err := http.NewRequest(http.MethodPost, identityRWURL+"/rpc/platform_identity_ticket_valid", bytes.NewReader(body))
	if err != nil {
		return false
	}
	req.Header.Set("Authorization", identityServiceAuth())
	req.Header.Set("Content-Type", "application/json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return false
	}
	var valid bool
	return json.NewDecoder(io.LimitReader(resp.Body, 64)).Decode(&valid) == nil && valid
}

func platformAdminRequest(method, path string, payload any, out any) error {
	key := env("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "")
	if key == "" {
		return errors.New("GoTrue admin credential is unavailable")
	}
	var body io.Reader
	if payload != nil {
		content, _ := json.Marshal(payload)
		body = bytes.NewReader(content)
	}
	req, err := http.NewRequest(method, identityAuthBackendURL()+path, body)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("Content-Type", "application/json")
	client := *httpClient
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return errors.New("GoTrue admin request failed")
	}
	if out == nil || resp.StatusCode == http.StatusNoContent {
		return nil
	}
	return json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(out)
}

func platformGoTrueSession(userID string) (v2TokenResponse, error) {
	return platformGoTrueSessionForEmail(userID, "")
}

func platformGoTrueSessionForEmail(userID, expectedEmail string) (v2TokenResponse, error) {
	var user struct {
		ID    string `json:"id"`
		Email string `json:"email"`
	}
	if err := platformAdminRequest(http.MethodGet, "/admin/users/"+userID, nil, &user); err != nil {
		return v2TokenResponse{}, err
	}
	if user.ID != userID || user.Email == "" || (expectedEmail != "" && user.Email != expectedEmail) {
		return v2TokenResponse{}, errors.New("GoTrue user mismatch")
	}
	var link struct {
		HashedToken      string `json:"hashed_token"`
		VerificationType string `json:"verification_type"`
	}
	if err := platformAdminRequest(http.MethodPost, "/admin/generate_link", map[string]string{
		"type": "magiclink", "email": user.Email,
	}, &link); err != nil {
		return v2TokenResponse{}, err
	}
	if link.HashedToken == "" || link.VerificationType != "magiclink" {
		return v2TokenResponse{}, errors.New("GoTrue link response is invalid")
	}
	content, _ := json.Marshal(map[string]string{"type": "magiclink", "token_hash": link.HashedToken})
	req, _ := http.NewRequest(http.MethodPost, identityAuthBackendURL()+"/verify", bytes.NewReader(content))
	req.Header.Set("Content-Type", "application/json")
	client := *httpClient
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	resp, err := client.Do(req)
	if err != nil {
		return v2TokenResponse{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return v2TokenResponse{}, errors.New("GoTrue verification failed")
	}
	var token v2TokenResponse
	if json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&token) != nil || token.AccessToken == "" || token.RefreshToken == "" {
		return token, errors.New("GoTrue session response is invalid")
	}
	var verified struct {
		ID string `json:"id"`
	}
	if agentBootstrapVerifyUser(context.Background(), token.AccessToken, &verified) != nil || verified.ID != userID {
		return token, errors.New("GoTrue session user mismatch")
	}
	return token, nil
}

func v2PlatformComplete(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	if origin != "" && origin != "https://auth.re8ch.com" && !platformOriginAllowed(origin, "tiktok") {
		return errorResp(403, "invalid_origin", "User Hub origin required", "")
	}
	var input struct {
		Ticket string `json:"ticket"`
		Action string `json:"action"`
	}
	if len(event.GetBody()) > 4096 || json.Unmarshal(event.GetBody(), &input) != nil || len(input.Ticket) < 32 ||
		(input.Action != "link" && input.Action != "create") {
		return errorResp(400, "invalid_request", "Ticket and account choice are required", origin)
	}
	ticketHash := sha256Hex(input.Ticket)
	if !platformTicketValid(ticketHash) {
		return errorResp(409, "ticket_expired", "Login ticket expired or was used", origin)
	}
	var userID string
	created := false
	if input.Action == "link" {
		auth, err := v2Bearer(event)
		if err != nil {
			return errorResp(401, "unauthorized", "Sign in before linking", origin)
		}
		var user struct {
			ID string `json:"id"`
		}
		if v2GetJSON(identityAuthBackendURL()+"/user", auth, &user) != nil || user.ID == "" {
			return errorResp(401, "unauthorized", "Session is not valid", origin)
		}
		userID = user.ID
	} else {
		// The generated address is an internal login alias, never a verified
		// contact address. Profile contact verification remains separate.
		alias := strings.ToLower(randomToken(20)) + "@identity.re8ch.invalid"
		var user struct {
			ID string `json:"id"`
		}
		if platformAdminRequest(http.MethodPost, "/admin/users", map[string]any{
			"email": alias, "email_confirm": true,
		}, &user) != nil || user.ID == "" {
			return errorResp(503, "account_create_failed", "Could not create account", origin)
		}
		userID = user.ID
		created = true
	}
	linkedID, err := platformRPC("platform_identity_complete", map[string]any{
		"p_ticket_hash": ticketHash, "p_user_id": userID,
	})
	if err != nil || linkedID != userID {
		if created {
			_ = platformAdminRequest(http.MethodDelete, "/admin/users/"+userID, nil, nil)
		}
		return errorResp(409, "link_failed", "Identity link was rejected or expired", origin)
	}
	token, err := platformGoTrueSession(userID)
	if err != nil {
		return errorResp(503, "session_unavailable", "Identity session is unavailable", origin)
	}
	return jsonResp(200, map[string]any{"status": "signed_in", "session": token}, origin)
}
