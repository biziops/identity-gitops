package main

import (
	"bytes"
	"encoding/json"
	"io"
	"mime"
	"net/http"
	"net/url"
	"strings"
	"unicode/utf8"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

// A narrow transport for the identity authority. No cookie fallback, service
// credential, retry or cross-origin redirect is permitted at this boundary.
func v2Privacy(event nuclio.Event, path string) nuclio.Response {
	origin := originOf(event)
	name := strings.TrimPrefix(path, "/v2/privacy/")
	readOnly := false
	switch name {
	case "my_identity_export", "my_account_requests", "admin_account_requests":
		readOnly = true
	case "request_account_action", "cancel_account_request", "admin_update_account_request":
	default:
		return errorResp(404, "not_found", "Unknown privacy operation", origin)
	}
	if event.GetMethod() != "POST" {
		r := errorResp(405, "method_not_allowed", "Use POST", origin)
		r.Headers["Allow"] = "POST, OPTIONS"
		return r
	}
	auth := strings.TrimSpace(event.GetHeaderString("Authorization"))
	if !strings.HasPrefix(auth, "Bearer ") || len(strings.Fields(auth)) != 2 {
		return errorResp(401, "unauthorized", "Explicit bearer required", origin)
	}
	parsed, err := url.Parse(event.GetURL())
	if err != nil || parsed.RawQuery != "" {
		return errorResp(400, "invalid_request", "Query parameters are not supported", origin)
	}
	media, _, err := mime.ParseMediaType(event.GetContentType())
	if err != nil || media != "application/json" {
		return errorResp(415, "unsupported_media_type", "Use application/json", origin)
	}
	if len(event.GetBody()) > 16384 {
		return errorResp(400, "invalid_request", "Request too large", origin)
	}
	var args map[string]json.RawMessage
	dec := json.NewDecoder(bytes.NewReader(event.GetBody()))
	if dec.Decode(&args) != nil || args == nil || dec.Decode(new(any)) != io.EOF {
		return errorResp(400, "invalid_request", "JSON object required", origin)
	}
	allowed := map[string]bool{}
	required := []string{}
	switch name {
	case "request_account_action":
		required = []string{"p_request_type"}
	case "cancel_account_request":
		required = []string{"p_request_id", "p_version"}
	case "admin_update_account_request":
		required = []string{"p_request_id", "p_version", "p_status", "p_note"}
		allowed["p_evidence_ref"] = true
	}
	for _, key := range required {
		allowed[key] = true
		if _, ok := args[key]; !ok {
			return errorResp(400, "invalid_request", "Missing required field", origin)
		}
	}
	for key, raw := range args {
		if !allowed[key] {
			return errorResp(400, "invalid_request", "Unknown field", origin)
		}
		if key == "p_evidence_ref" && string(raw) == "null" {
			continue
		}
		if key == "p_version" {
			var n int64
			if json.Unmarshal(raw, &n) != nil || n < 1 || n > 2147483647 {
				return errorResp(400, "invalid_request", "Invalid version", origin)
			}
			continue
		}
		var value string
		if string(raw) == "null" || json.Unmarshal(raw, &value) != nil || strings.ContainsRune(value, 0) {
			return errorResp(400, "invalid_request", "Invalid string field", origin)
		}
		valid := true
		switch key {
		case "p_request_id":
			valid = orgUserID.MatchString(value)
		case "p_request_type":
			valid = value == "export" || value == "delete"
		case "p_status":
			valid = value == "in_progress" || value == "completed" || value == "rejected"
		case "p_note":
			valid = len(strings.Trim(value, " ")) > 0 && utf8.RuneCountInString(value) <= 2000
		case "p_evidence_ref":
			valid = len(strings.Trim(value, " ")) > 0 && utf8.RuneCountInString(value) <= 500
		}
		if !valid {
			return errorResp(400, "invalid_request", "Invalid field value", origin)
		}
	}
	// SQL additionally enforces scope, live sessions, state transitions and evidence.
	base := identityRWURL
	if readOnly {
		base = identityROURL
	}
	req, err := http.NewRequest("POST", base+"/rpc/"+name, bytes.NewReader(event.GetBody()))
	if err != nil {
		return errorResp(503, "identity_unavailable", "Identity unavailable", origin)
	}
	req.Header.Set("Authorization", auth)
	req.Header.Set("Content-Type", "application/json")
	client := *httpClient
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	res, err := client.Do(req)
	if err != nil {
		return errorResp(503, "identity_unavailable", "Identity unavailable", origin)
	}
	defer res.Body.Close()
	data, err := io.ReadAll(io.LimitReader(res.Body, (2<<20)+1))
	if err != nil || len(data) > 2<<20 || !json.Valid(data) || res.StatusCode >= 300 && res.StatusCode < 400 || res.StatusCode >= 500 {
		return errorResp(503, "identity_unavailable", "Identity unavailable", origin)
	}
	if res.StatusCode >= 400 {
		var failure struct {
			Message string `json:"message"`
		}
		_ = json.Unmarshal(data, &failure)
		return errorResp(res.StatusCode, "privacy_request_failed", failure.Message, origin)
	}
	return jsonResp(res.StatusCode, json.RawMessage(data), origin)
}
