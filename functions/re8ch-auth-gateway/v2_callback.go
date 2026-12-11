package main

import (
	"bytes"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

func legacyCallbackMatches(event nuclio.Event, provider string) bool {
	var state oauthState
	if err := decodeSigned(readCookie(event.GetHeaderString("Cookie"), stateCookieName), &state); err != nil {
		return false
	}
	if state.Provider != provider || time.Now().After(state.ExpiresAt) {
		return false
	}
	values := query(event)
	if provider == "apple" && strings.EqualFold(event.GetMethod(), http.MethodPost) {
		if len(event.GetBody()) > 16384 {
			return false
		}
		var err error
		values, err = url.ParseQuery(string(event.GetBody()))
		if err != nil {
			return false
		}
	}
	return state.State != "" && state.State == values.Get("state")
}

func dispatchProviderCallback(event nuclio.Event, provider string) nuclio.Response {
	if provider != "google" && provider != "apple" {
		return handleProviderCallback(event, provider)
	}
	if legacyCallbackMatches(event, provider) {
		return handleProviderCallback(event, provider)
	}
	return proxyGoTrueCallback(event)
}

// The Google/Apple OAuth clients already return to api.re8ch.com. The gateway
// forwards only the callback payload to GoTrue, which owns its flow state and
// session. A matching old signed state still takes the legacy path.
func proxyGoTrueCallback(event nuclio.Event) nuclio.Response {
	method := strings.ToUpper(event.GetMethod())
	if method != http.MethodGet && method != http.MethodPost {
		return errorResp(405, "method_not_allowed", "Unsupported callback method", originOf(event))
	}
	if len(event.GetBody()) > 16384 {
		return errorResp(413, "callback_too_large", "OAuth callback is too large", originOf(event))
	}
	target := identityAuthBackendURL() + "/callback"
	if raw := requestURL(event).RawQuery; raw != "" {
		target += "?" + raw
	}
	req, err := http.NewRequest(method, target, bytes.NewReader(event.GetBody()))
	if err != nil {
		return errorResp(502, "gotrue_callback_failed", "Identity callback unavailable", originOf(event))
	}
	if method == http.MethodPost {
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	}
	client := *httpClient
	client.CheckRedirect = func(_ *http.Request, _ []*http.Request) error { return http.ErrUseLastResponse }
	resp, err := client.Do(req)
	if err != nil {
		return errorResp(502, "gotrue_callback_failed", "Identity callback unavailable", originOf(event))
	}
	defer resp.Body.Close()
	if resp.StatusCode < 300 || resp.StatusCode >= 400 || resp.Header.Get("Location") == "" {
		return errorResp(502, "gotrue_callback_failed", "Identity callback was rejected", originOf(event))
	}
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 1024))
	headers := map[string]interface{}{"Location": resp.Header.Get("Location"), "Cache-Control": "no-store"}
	if cookies := resp.Header.Values("Set-Cookie"); len(cookies) > 0 {
		headers["Set-Cookie"] = cookies
	}
	return nuclio.Response{StatusCode: resp.StatusCode, Headers: headers, Body: []byte{}}
}
