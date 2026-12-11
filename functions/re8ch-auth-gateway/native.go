package main

import (
	"bytes"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"io"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

func nativeMiniProgramLogin(event nuclio.Event, provider string) nuclio.Response {
	origin := originOf(event)
	body := parseBody(event)
	code := strings.TrimSpace(asString(body["code"]))
	if code == "" {
		return errorResp(400, "invalid_request", "Login code is required", origin)
	}
	subject, issuer, err := exchangeNativeCode(provider, code)
	if err != nil {
		return errorResp(503, "provider_unavailable", err.Error(), origin)
	}
	sess := newSessionEnvelope()
	alias := sha256Hex(provider + ":" + subject)[:32] + "@identity.re8ch.invalid"
	out, err := rpcMap(routeRW, "auth_identity_upsert", map[string]any{
		"p_provider": provider, "p_external_subject": subject, "p_external_issuer": issuer,
		"p_email": alias, "p_email_verified": false, "p_name": "", "p_avatar_url": "", "p_groups": []string{},
		"p_service": "payment", "p_session_token_hash": sess.TokenHash, "p_session_expires_at": sess.ExpiresAt.Format(time.RFC3339),
		"p_device_key": deviceKey(event), "p_user_agent": event.GetHeaderString("User-Agent"), "p_ip": clientIP(event),
	})
	if err != nil {
		return errorResp(500, "identity_upsert_failed", "Unable to create identity", origin)
	}
	id, err := identityFromMap(out)
	if err != nil {
		return errorResp(500, "identity_failed", err.Error(), origin)
	}
	return jsonResp(200, map[string]any{"identity": id, "access_token": sess.Token, "token_type": "Bearer", "expires_at": sess.ExpiresAt}, origin, sessionCookie(sess.Token, sess.ExpiresAt))
}

func exchangeNativeCode(provider, code string) (string, string, error) {
	switch provider {
	case "wechat":
		return exchangeWeChatCode(code)
	case "alipay":
		return exchangeAlipayCode(code)
	default:
		return "", "", errors.New("unsupported native provider")
	}
}

func exchangeWeChatCode(code string) (string, string, error) {
	appID, secret := env("WECHAT_MINI_APP_ID", ""), env("WECHAT_MINI_APP_SECRET", "")
	if appID == "" || secret == "" {
		return "", "", errors.New("WeChat mini program is not configured")
	}
	query := url.Values{"appid": {appID}, "secret": {secret}, "js_code": {code}, "grant_type": {"authorization_code"}}
	req, _ := http.NewRequest(http.MethodGet, "https://api.weixin.qq.com/sns/jscode2session?"+query.Encode(), nil)
	res, err := httpClient.Do(req)
	if err != nil {
		return "", "", err
	}
	defer res.Body.Close()
	var result map[string]any
	if json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&result) != nil {
		return "", "", errors.New("invalid WeChat response")
	}
	if message := asString(result["errmsg"]); message != "" {
		return "", "", errors.New("WeChat rejected login code")
	}
	subject := asString(result["unionid"])
	if subject == "" {
		subject = asString(result["openid"])
	}
	if subject == "" {
		return "", "", errors.New("WeChat response missing subject")
	}
	return subject, "https://api.weixin.qq.com/" + appID, nil
}

func exchangeAlipayCode(code string) (string, string, error) {
	appID, privateKey := env("ALIPAY_MINI_APP_ID", ""), env("ALIPAY_MINI_PRIVATE_KEY", "")
	if appID == "" || privateKey == "" {
		return "", "", errors.New("Alipay mini program is not configured")
	}
	params := url.Values{"app_id": {appID}, "method": {"alipay.system.oauth.token"}, "format": {"JSON"}, "charset": {"utf-8"}, "sign_type": {"RSA2"}, "timestamp": {time.Now().Format("2006-01-02 15:04:05")}, "version": {"1.0"}, "grant_type": {"authorization_code"}, "code": {code}}
	signature, err := rsa2Sign(params, privateKey)
	if err != nil {
		return "", "", errors.New("invalid Alipay signing key")
	}
	params.Set("sign", signature)
	req, _ := http.NewRequest(http.MethodPost, "https://openapi.alipay.com/gateway.do", bytes.NewBufferString(params.Encode()))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	res, err := httpClient.Do(req)
	if err != nil {
		return "", "", err
	}
	defer res.Body.Close()
	var envelope map[string]any
	if json.NewDecoder(io.LimitReader(res.Body, 1<<20)).Decode(&envelope) != nil {
		return "", "", errors.New("invalid Alipay response")
	}
	result := asMap(envelope["alipay_system_oauth_token_response"])
	subject := asString(result["user_id"])
	if subject == "" {
		subject = asString(result["open_id"])
	}
	if subject == "" {
		return "", "", errors.New("Alipay rejected login code")
	}
	return subject, "https://openapi.alipay.com/" + appID, nil
}

func rsa2Sign(values url.Values, keyText string) (string, error) {
	keys := make([]string, 0, len(values))
	for key := range values {
		if key != "sign" && values.Get(key) != "" {
			keys = append(keys, key)
		}
	}
	sort.Strings(keys)
	pairs := make([]string, 0, len(keys))
	for _, key := range keys {
		pairs = append(pairs, key+"="+values.Get(key))
	}
	digest := sha256.Sum256([]byte(strings.Join(pairs, "&")))
	block, _ := pem.Decode([]byte(strings.ReplaceAll(keyText, "\\n", "\n")))
	if block == nil {
		return "", errors.New("invalid PEM")
	}
	parsed, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	var key *rsa.PrivateKey
	if err == nil {
		key, _ = parsed.(*rsa.PrivateKey)
	} else {
		key, err = x509.ParsePKCS1PrivateKey(block.Bytes)
	}
	if err != nil || key == nil {
		return "", errors.New("invalid RSA key")
	}
	signature, err := rsa.SignPKCS1v15(rand.Reader, key, crypto.SHA256, digest[:])
	if err != nil {
		return "", err
	}
	return base64.StdEncoding.EncodeToString(signature), nil
}
