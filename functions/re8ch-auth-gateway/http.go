package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

func originOf(event nuclio.Event) string { return event.GetHeaderString("Origin") }

func cors(origin string) map[string]interface{} {
	if origin == "" {
		origin = "*"
	}
	return map[string]interface{}{
		"Access-Control-Allow-Origin":      origin,
		"Access-Control-Allow-Credentials": "true",
		"Access-Control-Allow-Headers":     "Accept, Authorization, Content-Length, Content-Type, Cookie, X-Requested-With, X-Forwarded-For, X-Forwarded-Host, X-Forwarded-Proto",
		"Access-Control-Allow-Methods":     "GET, POST, PUT, PATCH, DELETE, OPTIONS, HEAD",
		"Access-Control-Max-Age":           "86400",
		"Vary":                             "Origin",
	}
}

func jsonResp(status int, body any, origin string, cookies ...string) nuclio.Response {
	raw, _ := json.Marshal(body)
	headers := cors(origin)
	headers["Cache-Control"] = "no-store"
	var nonEmpty []string
	for _, cookie := range cookies {
		if strings.TrimSpace(cookie) != "" {
			nonEmpty = append(nonEmpty, cookie)
		}
	}
	if len(nonEmpty) == 1 {
		headers["Set-Cookie"] = nonEmpty[0]
	} else if len(nonEmpty) > 1 {
		headers["Set-Cookie"] = nonEmpty
	}
	return nuclio.Response{StatusCode: status, ContentType: "application/json; charset=utf-8", Headers: headers, Body: raw}
}

func htmlResp(status int, body string, origin string, cookies ...string) nuclio.Response {
	headers := cors(origin)
	headers["Cache-Control"] = "no-store"
	var nonEmpty []string
	for _, cookie := range cookies {
		if strings.TrimSpace(cookie) != "" {
			nonEmpty = append(nonEmpty, cookie)
		}
	}
	if len(nonEmpty) == 1 {
		headers["Set-Cookie"] = nonEmpty[0]
	} else if len(nonEmpty) > 1 {
		headers["Set-Cookie"] = nonEmpty
	}
	return nuclio.Response{StatusCode: status, ContentType: "text/html; charset=utf-8", Headers: headers, Body: []byte(body)}
}

func redirectResp(location string, cookies ...string) nuclio.Response {
	headers := map[string]interface{}{"Location": location, "Cache-Control": "no-store"}
	var nonEmpty []string
	for _, cookie := range cookies {
		if strings.TrimSpace(cookie) != "" {
			nonEmpty = append(nonEmpty, cookie)
		}
	}
	if len(nonEmpty) == 1 {
		headers["Set-Cookie"] = nonEmpty[0]
	} else if len(nonEmpty) > 1 {
		headers["Set-Cookie"] = nonEmpty
	}
	return nuclio.Response{StatusCode: 302, Headers: headers, Body: []byte{}}
}

func errorResp(status int, code, message, origin string) nuclio.Response {
	return jsonResp(status, map[string]any{"error": map[string]any{"code": code, "message": message}}, origin)
}

func parseBody(event nuclio.Event) map[string]any {
	var out map[string]any
	if len(event.GetBody()) == 0 {
		return map[string]any{}
	}
	if err := json.Unmarshal(event.GetBody(), &out); err != nil {
		return map[string]any{}
	}
	return out
}

func cookieHeader(name, value string, expires time.Time, maxAge int) string {
	parts := []string{
		name + "=" + value,
		"Path=/",
		"HttpOnly",
		"Secure",
		"SameSite=Lax",
	}
	if cookieDomain != "" {
		parts = append(parts, "Domain="+cookieDomain)
	}
	if maxAge >= 0 {
		parts = append(parts, fmt.Sprintf("Max-Age=%d", maxAge))
	}
	if !expires.IsZero() {
		parts = append(parts, "Expires="+expires.UTC().Format(http.TimeFormat))
	}
	return strings.Join(parts, "; ")
}

func clearCookie(name string) string {
	return cookieHeader(name, "", time.Unix(0, 0), 0)
}

func readCookie(raw, name string) string {
	req := http.Request{Header: http.Header{"Cookie": []string{raw}}}
	cookie, err := req.Cookie(name)
	if err != nil {
		return ""
	}
	return cookie.Value
}

func sessionCookie(token string, expires time.Time) string {
	return cookieHeader(cookieName, token, expires, int(time.Until(expires).Seconds()))
}

func sessionFromEvent(event nuclio.Event) string {
	if token := readCookie(event.GetHeaderString("Cookie"), cookieName); token != "" {
		return token
	}
	auth := strings.TrimSpace(event.GetHeaderString("Authorization"))
	if strings.HasPrefix(strings.ToLower(auth), "bearer ") {
		return strings.TrimSpace(auth[7:])
	}
	return ""
}
