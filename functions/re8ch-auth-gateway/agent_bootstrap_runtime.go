package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

type agentBootstrapInput struct {
	independent       bool   // Determined by the authenticated route, never decoded from JSON.
	LoginMethod       string `json:"loginMethod,omitempty"`
	Action            string `json:"action,omitempty"`
	UserID            string `json:"userId"`
	ExpectedEmail     string `json:"expectedEmail"`
	OrganizationRef   string `json:"organizationRef"`
	RuntimeUID        string `json:"runtimeUID"`
	ProviderSandboxID string `json:"providerSandboxId"`
	AgentManaged      bool   `json:"agentManaged"`
	Apply             bool   `json:"apply"`
	PlanHash          string `json:"planHash,omitempty"`
	IdempotencyKey    string `json:"idempotencyKey"`
}

type agentBootstrapReceipt struct {
	Revision          string `json:"revision,omitempty"`
	PreviousRevision  string `json:"previousRevision,omitempty"`
	PreviousPlanHash  string `json:"previousPlanHash,omitempty"`
	PreviousExpiresAt string `json:"previousExpiresAt,omitempty"`
	State             string `json:"state"`
	PlanHash          string `json:"planHash"`
	CustodyRef        string `json:"custodyRef"`
	ExpiresAt         string `json:"expiresAt"`
}

// No provider response, GoTrue response or error text is forwarded to callers.
// Each boundary returns an allowlisted receipt; secrets stay in the call stack.
func agentBootstrapJSON(ctx context.Context, endpoint, auth string, input, output any) error {
	return agentBootstrapRequest(ctx, endpoint, auth, "", input, output)
}
func agentBootstrapCustodyJSON(ctx context.Context, endpoint, auth string, input, output any) error {
	secret := env("AGENT_SESSION_CUSTODY_SERVICE_TOKEN", "")
	if secret == "" {
		return errors.New("custody service identity unavailable")
	}
	return agentBootstrapRequest(ctx, endpoint, auth, secret, input, output)
}

type independentCallback struct{}

func agentBootstrapRequest(ctx context.Context, endpoint, auth, serviceSecret string, input, output any) error {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	raw, err := json.Marshal(input)
	if err != nil {
		return errors.New("invalid internal request")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(raw))
	if err != nil {
		return errors.New("invalid authority")
	}
	req.Header.Set("Authorization", auth)
	if serviceSecret != "" {
		req.Header.Set("X-RE8CH-Custody-Service-Token", serviceSecret)
		if ctx.Value(independentCallback{}) == true {
			req.Header.Set("X-RE8CH-Enrollment-Receiver", "independent-v1")
		}
	}
	req.Header.Set("Content-Type", "application/json")
	client := *httpClient
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	resp, err := client.Do(req)
	if err != nil {
		return errors.New("authority unavailable")
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return errors.New("authority rejected operation")
	}
	if output == nil {
		return nil
	}
	if json.NewDecoder(io.LimitReader(resp.Body, 32768)).Decode(output) != nil {
		return errors.New("invalid authority response")
	}
	return nil
}

func agentCustodyURL() (string, error) {
	endpoint := env("AGENT_SESSION_CUSTODY_URL", "")
	u, err := url.Parse(endpoint)
	if err != nil || u.Host == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" ||
		(u.Scheme != "https" && !(u.Scheme == "http" && u.Hostname() == "127.0.0.1")) {
		return "", errors.New("private custody authority unavailable")
	}
	return endpoint, nil
}

func agentBootstrapRPC(ctx context.Context, auth, action string, in agentBootstrapInput, receipt agentBootstrapReceipt) (agentBootstrapReceipt, error) {
	var result agentBootstrapReceipt
	err := agentBootstrapJSON(ctx, identityRWURL+"/rpc/platform_agent_session_bootstrap", auth,
		map[string]any{"p_action": action, "p_target": in, "p_receipt": receipt}, &result)
	return result, err
}

func agentBootstrapCustody(ctx context.Context, endpoint, auth, action string, in agentBootstrapInput, receipt agentBootstrapReceipt, session *v2TokenResponse) (agentBootstrapReceipt, error) {
	var result agentBootstrapReceipt
	if in.independent {
		ctx = context.WithValue(ctx, independentCallback{}, true)
	}
	payload := map[string]any{"action": action, "target": in, "receipt": receipt}
	if session != nil {
		payload["session"] = session
	}
	err := agentBootstrapCustodyJSON(ctx, endpoint, auth, payload, &result)
	if err == nil {
		deadline, parseErr := time.Parse(time.RFC3339, result.ExpiresAt)
		maximum, maxErr := time.Parse(time.RFC3339, receipt.ExpiresAt)
		expectedState := map[string]string{"plan": "planned", "reserve": "reserved", "seal": "sealed", "revoke": "revoked"}[action]
		if parseErr != nil || maxErr != nil || result.State != expectedState || result.PlanHash != receipt.PlanHash ||
			result.CustodyRef != "credential://agent-session/"+in.RuntimeUID || deadline.After(maximum) ||
			(action != "revoke" && !deadline.After(time.Now())) {
			err = errors.New("invalid custody acknowledgement")
		}
	}
	return result, err
}

func agentBootstrapVerifyUser(ctx context.Context, token string, out any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, identityAuthBackendURL()+"/user", nil)
	if err != nil {
		return errors.New("identity authority unavailable")
	}
	req.Header.Set("Authorization", "Bearer "+token)
	client := *httpClient
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	resp, err := client.Do(req)
	if err != nil {
		return errors.New("identity authority unavailable")
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 || json.NewDecoder(io.LimitReader(resp.Body, 32768)).Decode(out) != nil {
		return errors.New("identity verification failed")
	}
	return nil
}

func revokeBootstrapSession(token v2TokenResponse) bool {
	if token.AccessToken == "" {
		return true
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, identityAuthBackendURL()+"/logout?scope=local", nil)
	if err != nil {
		return false
	}
	req.Header.Set("Authorization", "Bearer "+token.AccessToken)
	client := *httpClient
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	resp, err := client.Do(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	return resp.StatusCode >= 200 && resp.StatusCode < 300
}

func v2AgentSessionBootstrap(event nuclio.Event) nuclio.Response {
	return agentSessionBootstrap(event, false)
}

func agentSessionBootstrap(event nuclio.Event, independent bool) nuclio.Response {
	origin := originOf(event)
	grant := v2PlatformSession(event)
	var actor struct {
		Admin   bool   `json:"platformAdmin"`
		Subject string `json:"subject"`
	}
	if grant.StatusCode != 200 {
		return grant
	}
	if json.Unmarshal(grant.Body, &actor) != nil || !actor.Admin || !orgUserID.MatchString(actor.Subject) {
		return errorResp(403, "forbidden", "Human platform administrator required", origin)
	}
	var in agentBootstrapInput
	if len(event.GetBody()) > 4096 {
		return errorResp(400, "invalid_request", "Invalid bootstrap target", origin)
	}
	decoder := json.NewDecoder(bytes.NewReader(event.GetBody()))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&in) != nil || (in.LoginMethod != "" && in.LoginMethod != "password" && in.LoginMethod != "one-time-link") || (in.Action != "" && in.Action != "revoke" && in.Action != "renew") || (in.Action == "revoke" && in.Apply) || (in.Action == "renew" && in.LoginMethod == "password") || decoder.Decode(new(any)) != io.EOF || !in.AgentManaged || !orgUserID.MatchString(in.UserID) ||
		!orgReference.MatchString(in.OrganizationRef) || in.OrganizationRef == "admin" || in.UserID == actor.Subject ||
		!orgUserID.MatchString(in.RuntimeUID) || in.ProviderSandboxID == "" || len(in.ProviderSandboxID) > 128 ||
		in.ExpectedEmail == "" || len(in.ExpectedEmail) > 254 || len(in.IdempotencyKey) < 16 || len(in.IdempotencyKey) > 128 ||
		(in.Apply && (len(in.PlanHash) != 64)) {
		return errorResp(400, "invalid_request", "Exact managed identity and runtime required", origin)
	}
	if independent && (in.LoginMethod != "one-time-link" || in.OrganizationRef != "re8ch" || !in.AgentManaged) {
		return errorResp(400, "invalid_request", "Ordinary tenant session required", origin)
	}
	in.independent = independent
	in.UserID = strings.ToLower(in.UserID)
	in.RuntimeUID = strings.ToLower(in.RuntimeUID)
	endpoint, err := agentCustodyURL()
	if err != nil || env("AGENT_SESSION_CUSTODY_SERVICE_TOKEN", "") == "" {
		return errorResp(503, "custody_unavailable", "Private runtime custody unavailable", origin)
	}
	auth, _ := v2Bearer(event)
	if in.Action == "renew" {
		return agentRenewRuntime(event, in, endpoint, auth)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	action := "plan"
	if in.Apply {
		action = "reserve"
	}
	if in.Action == "revoke" {
		action = "inspect"
	}
	// The durable identity authority rechecks first-login eligibility and atomically
	// reserves the account before credentials are initialized. Completed replay is
	// metadata-only and never reaches GoTrue again.
	receipt, err := agentBootstrapRPC(ctx, auth, action, in, agentBootstrapReceipt{})
	if err != nil {
		return errorResp(409, "bootstrap_not_authorized", "Bootstrap target is not eligible or plan changed", origin)
	}
	if in.Action == "revoke" {
		if receipt.State == "revoked" {
			return jsonResp(200, receipt, origin)
		}
		if receipt.State != "sealed" && receipt.State != "reserved" && receipt.State != "failed" && receipt.State != "recovery" {
			return errorResp(409, "invalid_state", "No active bootstrap custody", origin)
		}
		_, err = agentBootstrapCustody(ctx, endpoint, auth, "revoke", in, receipt, nil)
		if err != nil {
			return errorResp(503, "revocation_pending", "Runtime session revocation unavailable", origin)
		}
		result, err := agentBootstrapRPC(ctx, auth, "revoke", in, receipt)
		if err != nil {
			return errorResp(503, "revocation_pending", "Revocation receipt unavailable", origin)
		}
		return jsonResp(200, result, origin)
	}
	if receipt.State == "sealed" {
		return jsonResp(200, receipt, origin)
	}
	custody, err := agentBootstrapCustody(ctx, endpoint, auth, action, in, receipt, nil)
	if err != nil {
		if in.Apply {
			_, _ = agentBootstrapRPC(ctx, auth, "fail", in, receipt)
		} else {
			// A rejected runtime preview must not pin a typo to this untouched user.
			// Identity permits this exact CAS cancellation only while still planned
			// and independently still eligible for first login.
			_, _ = agentBootstrapRPC(ctx, auth, "cancel", in, receipt)
		}
		return errorResp(503, "custody_unavailable", "Runtime reservation unavailable", origin)
	}
	if !in.Apply {
		return jsonResp(200, custody, origin)
	}
	// Once reserved, any uncertain outcome stays terminal/recovery-required. Never
	// retry password initialization with another secret after a network failure.
	var token v2TokenResponse
	mutationAttempted := false
	fail := func() nuclio.Response {
		revoked := revokeBootstrapSession(token)
		_, custodyErr := agentBootstrapCustody(context.Background(), endpoint, auth, "revoke", in, custody, nil)
		terminal := "fail"
		if !revoked || custodyErr != nil || (mutationAttempted && token.AccessToken == "") {
			terminal = "recovery"
		}
		_, _ = agentBootstrapRPC(context.Background(), auth, terminal, in, receipt)
		return errorResp(503, "bootstrap_recovery_required", "Bootstrap failed; explicit recovery required", origin)
	}
	if in.LoginMethod == "one-time-link" {
		mutationAttempted = true
		token, err = platformGoTrueSessionForEmail(in.UserID, in.ExpectedEmail)
	} else {
		secret := make([]byte, 48)
		if _, err = rand.Read(secret); err != nil {
			return fail()
		}
		password := base64.RawURLEncoding.EncodeToString(secret)
		mutationAttempted = true
		status, _ := userAdminRequest(http.MethodPut, "/admin/users/"+in.UserID, map[string]any{"password": password})
		if status < 200 || status >= 300 {
			return fail()
		}
		err = agentBootstrapJSON(ctx, identityAuthBackendURL()+"/token?grant_type=password", "", map[string]string{"email": in.ExpectedEmail, "password": password}, &token)
		password = ""
		clear(secret)
	}
	if err != nil || token.AccessToken == "" || token.RefreshToken == "" || token.ExpiresIn <= 0 {
		return fail()
	}
	var verified struct {
		ID string `json:"id"`
	}
	if agentBootstrapVerifyUser(ctx, token.AccessToken, &verified) != nil || verified.ID != in.UserID {
		return fail()
	}
	var selected struct {
		TenantRef string `json:"tenantRef"`
		Active    bool   `json:"active"`
	}
	if agentBootstrapJSON(ctx, identityRWURL+"/rpc/select_active_organization", "Bearer "+token.AccessToken, map[string]string{"p_tenant_ref": in.OrganizationRef}, &selected) != nil || !selected.Active || selected.TenantRef != in.OrganizationRef {
		return fail()
	}
	var contexts []struct {
		TenantRef string `json:"tenant_ref"`
		Active    bool   `json:"is_active"`
	}
	if agentBootstrapJSON(ctx, identityRWURL+"/rpc/my_tenant_runtime_contexts", "Bearer "+token.AccessToken, map[string]any{}, &contexts) != nil {
		return fail()
	}
	active := 0
	for _, entry := range contexts {
		if entry.Active {
			active++
			if entry.TenantRef != in.OrganizationRef {
				return fail()
			}
		}
	}
	if active != 1 {
		return fail()
	}
	sealed, err := agentBootstrapCustody(ctx, endpoint, auth, "seal", in, custody, &token)
	if err != nil || sealed.State != "sealed" || sealed.CustodyRef != custody.CustodyRef {
		return fail()
	}
	completed, err := agentBootstrapRPC(ctx, auth, "complete", in, sealed)
	if err != nil {
		return fail()
	}
	return jsonResp(200, completed, origin)
}
