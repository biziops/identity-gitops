package main

import (
	"net/url"
	"strings"
	"testing"
)

func TestTikTokWebsiteStartUsesLoginKitAndSignedState(t *testing.T) {
	t.Setenv("TIKTOK_CLIENT_KEY", "website-key")
	t.Setenv("TIKTOK_CLIENT_SECRET", "website-secret")
	resp := v2MetaStart(&testEvent{method: "GET", url: "https://api.re8ch.com/auth/v2/platform/start/tiktok"}, "tiktok")
	if resp.StatusCode != 302 {
		t.Fatalf("status = %d", resp.StatusCode)
	}
	location, err := url.Parse(resp.Headers["Location"].(string))
	if err != nil || location.Host != "www.tiktok.com" || location.Path != "/v2/auth/authorize/" ||
		location.Query().Get("client_key") != "website-key" || location.Query().Get("scope") != "user.info.basic" ||
		location.Query().Get("redirect_uri") != "https://api.re8ch.com/auth/v2/platform/callback/tiktok" {
		t.Fatalf("unexpected TikTok authorization URL: %s", location)
	}
	cookie := resp.Headers["Set-Cookie"].(string)
	var state metaLoginState
	if err := decodeSigned(strings.SplitN(strings.SplitN(cookie, ";", 2)[0], "=", 2)[1], &state); err != nil ||
		state.Provider != "tiktok" || state.Nonce == "" || state.Nonce != location.Query().Get("state") {
		t.Fatal("TikTok login state is invalid")
	}
}
