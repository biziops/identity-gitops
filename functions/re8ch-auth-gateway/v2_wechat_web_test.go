package main

import (
	"net/url"
	"strings"
	"testing"
	"time"
)

func TestWechatWebsiteStartUsesSeparateAppAndSignedLinkState(t *testing.T) {
	t.Setenv("WECHAT_WEB_APP_ID", "website-app")
	t.Setenv("WECHAT_WEB_APP_SECRET", "website-secret")
	resp := v2MetaStart(&testEvent{method: "GET", url: "https://api.re8ch.com/auth/v2/platform/start/wechat?intent=link"}, "wechat")
	if resp.StatusCode != 302 {
		t.Fatalf("status = %d", resp.StatusCode)
	}
	location, err := url.Parse(resp.Headers["Location"].(string))
	if err != nil || location.Host != "open.weixin.qq.com" || location.Path != "/connect/qrconnect" ||
		location.Query().Get("appid") != "website-app" || location.Query().Get("scope") != "snsapi_login" ||
		location.Query().Get("redirect_uri") != "https://api.re8ch.com/auth/v2/platform/callback/wechat" {
		t.Fatalf("unexpected WeChat authorization URL: %s", location)
	}
	cookie, ok := resp.Headers["Set-Cookie"].(string)
	if !ok || !strings.HasPrefix(cookie, metaStateCookie+"=") {
		t.Fatal("missing state cookie")
	}
	var state metaLoginState
	if err := decodeSigned(strings.SplitN(strings.SplitN(cookie, ";", 2)[0], "=", 2)[1], &state); err != nil ||
		state.Provider != "wechat" || !state.Link || time.Now().After(state.ExpiresAt) || state.Nonce != location.Query().Get("state") {
		t.Fatal("WeChat link state is invalid")
	}
}
