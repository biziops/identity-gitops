package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"strings"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

// Session entitlements belong to the shared identity service. The RPC validates
// the caller's actual GoTrue session and records its first membership decision.
// No service credential or caller-supplied subject may substitute for the bearer.
func v2PlatformSession(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	// Privileged machine APIs require an explicit bearer. Do not let ambient
	// browser cookies turn a cross-origin request into an Admin session.
	if !strings.HasPrefix(strings.TrimSpace(event.GetHeaderString("Authorization")), "Bearer ") {
		return errorResp(401, "unauthorized", "Explicit GoTrue bearer required", origin)
	}
	auth, err := v2Bearer(event)
	if err != nil {
		return errorResp(401, "unauthorized", "GoTrue session required", origin)
	}
	var user struct {
		ID string `json:"id"`
	}
	if err = v2GetJSON(env("IDENTITY_USER_URL", identityAuthBackendURL()+"/user"), auth, &user); err != nil || user.ID == "" {
		return identityValidationFailure(err, origin)
	}
	if managedAdminAgentCanonical(user.ID) {
		return managedAdminAgentPlatformSession(auth, user.ID, origin)
	}
	req, err := http.NewRequest(http.MethodPost, identityRWURL+"/rpc/platform_session_entitlement", bytes.NewBufferString("{}"))
	if err != nil {
		return errorResp(503, "identity_unavailable", "Identity service unavailable", origin)
	}
	req.Header.Set("Authorization", auth)
	req.Header.Set("Content-Type", "application/json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return errorResp(503, "identity_unavailable", "Identity service unavailable", origin)
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		status := 503
		if resp.StatusCode == 401 || resp.StatusCode == 403 {
			status = 401
		}
		return errorResp(status, "session_unavailable", "Session entitlement unavailable", origin)
	}
	var grant struct {
		SessionID string `json:"sessionId"`
		Subject   string `json:"subject"`
		Admin     bool   `json:"platformAdmin"`
	}
	if err = json.NewDecoder(io.LimitReader(resp.Body, 65536)).Decode(&grant); err != nil || grant.Subject != user.ID || strings.TrimSpace(grant.SessionID) == "" {
		return errorResp(503, "identity_unavailable", "Invalid session entitlement", origin)
	}
	return jsonResp(200, grant, origin)
}
