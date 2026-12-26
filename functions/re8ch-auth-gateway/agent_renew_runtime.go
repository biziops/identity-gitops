package main

import (
	"context"
	"errors"
	nuclio "github.com/nuclio/nuclio-sdk-go"
	"time"
)

func agentRenewRPC(ctx context.Context, auth, action string, in agentBootstrapInput, receipt agentBootstrapReceipt) (agentBootstrapReceipt, error) {
	var result agentBootstrapReceipt
	err := agentBootstrapJSON(ctx, identityRWURL+"/rpc/platform_agent_session_renew", auth, map[string]any{"p_action": action, "p_target": in, "p_receipt": receipt}, &result)
	return result, err
}
func sameAgentReceiptTime(a, b string) bool {
	x, e := time.Parse(time.RFC3339Nano, a)
	if e != nil {
		return false
	}
	y, e := time.Parse(time.RFC3339Nano, b)
	return e == nil && x.UTC().Round(time.Microsecond).Equal(y.UTC().Round(time.Microsecond))
}
func agentRenewCustody(ctx context.Context, endpoint, auth, action string, in agentBootstrapInput, receipt agentBootstrapReceipt, session *v2TokenResponse) (agentBootstrapReceipt, error) {
	var result agentBootstrapReceipt
	if in.independent {
		ctx = context.WithValue(ctx, independentCallback{}, true)
	}
	payload := map[string]any{"action": action, "target": in, "receipt": receipt}
	if session != nil {
		payload["session"] = session
	}
	err := agentBootstrapCustodyJSON(ctx, endpoint, auth, payload, &result)
	if err != nil {
		return result, err
	}
	if result.CustodyRef != "credential://agent-session/"+in.RuntimeUID || len(result.PlanHash) != 64 || result.Revision == "" || result.PreviousRevision == "" {
		return result, errors.New("invalid renewal acknowledgement")
	}
	expiry, e := time.Parse(time.RFC3339, result.ExpiresAt)
	if e != nil || (action != "renew-cancel" && !expiry.After(time.Now())) || expiry.After(time.Now().Add(time.Hour)) {
		return result, errors.New("invalid renewal expiry")
	}
	if action == "renew-plan" {
		if result.State != "planned" || result.PreviousPlanHash != receipt.PlanHash || !sameAgentReceiptTime(result.PreviousExpiresAt, receipt.ExpiresAt) || result.Revision != result.PreviousRevision {
			return result, errors.New("renewal prior receipt mismatch")
		}
	} else {
		if result.PlanHash != receipt.PlanHash || result.PreviousRevision != receipt.PreviousRevision || result.PreviousPlanHash != receipt.PreviousPlanHash || !sameAgentReceiptTime(result.PreviousExpiresAt, receipt.PreviousExpiresAt) {
			return result, errors.New("renewal CAS mismatch")
		}
		maximum, e := time.Parse(time.RFC3339, receipt.ExpiresAt)
		if e != nil || expiry.After(maximum) {
			return result, errors.New("renewal expiry expanded")
		}
		expected := map[string]string{"renew-reserve": "reserved", "reseal": "sealed", "renew-cancel": "cancelled"}[action]
		if expected != "" && result.State != expected {
			return result, errors.New("renewal state mismatch")
		}
		if action == "renew-status" && result.State != "sealed" && result.State != "reserved" && result.State != "recovery_required" && result.State != "cancelled" {
			return result, errors.New("renewal status mismatch")
		}
	}
	return result, nil
}
func agentRenewRuntime(event nuclio.Event, in agentBootstrapInput, endpoint, auth string) nuclio.Response {
	origin := originOf(event)
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	current, err := agentRenewRPC(ctx, auth, "inspect", in, agentBootstrapReceipt{})
	if err != nil {
		return errorResp(409, "renewal_not_authorized", "Existing sealed owner receipt required", origin)
	}
	if in.Apply && in.PlanHash != current.PlanHash {
		return errorResp(409, "renewal_plan_changed", "Exact renewal plan required", origin)
	}
	if current.State == "sealed" {
		return jsonResp(200, current, origin)
	}
	if !in.Apply {
		if current.State == "planned" {
			return jsonResp(200, current, origin)
		}
		if current.State != "current" {
			return errorResp(409, "renewal_recovery_required", "Previous renewal requires recovery", origin)
		}
		planned, err := agentRenewCustody(ctx, endpoint, auth, "renew-plan", in, current, nil)
		if err != nil {
			return errorResp(409, "renewal_plan_rejected", "Exact runtime receipt changed", origin)
		}
		saved, err := agentRenewRPC(ctx, auth, "plan", in, planned)
		if err != nil {
			return errorResp(409, "renewal_plan_rejected", "Renewal ownership or plan changed", origin)
		}
		return jsonResp(200, saved, origin)
	}
	if in.PlanHash != current.PlanHash {
		return errorResp(409, "renewal_plan_changed", "Exact renewal plan required", origin)
	}
	if current.State == "reserved" || current.State == "recovery" {
		status, e := agentRenewCustody(ctx, endpoint, auth, "renew-status", in, current, nil)
		if e == nil && status.State == "sealed" {
			completed, e := agentRenewRPC(ctx, auth, "complete", in, status)
			if e == nil {
				return jsonResp(200, completed, origin)
			}
		}
		return errorResp(409, "renewal_recovery_required", "Renewal outcome requires metadata recovery", origin)
	}
	if current.State != "planned" {
		return errorResp(409, "renewal_recovery_required", "Renewal is not retryable", origin)
	}
	reserved, err := agentRenewRPC(ctx, auth, "reserve", in, current)
	if err != nil {
		return errorResp(409, "renewal_plan_changed", "Renewal plan changed or consumed", origin)
	}
	custody, err := agentRenewCustody(ctx, endpoint, auth, "renew-reserve", in, reserved, nil)
	if err != nil {
		_, _ = agentRenewRPC(context.Background(), auth, "fail", in, reserved)
		return errorResp(409, "renewal_reservation_failed", "Existing custody changed; previous session retained", origin)
	}
	var token v2TokenResponse
	fail := func() nuclio.Response {
		cleanup, c := context.WithTimeout(context.Background(), 15*time.Second)
		defer c()
		_, custodyErr := agentRenewCustody(cleanup, endpoint, auth, "renew-cancel", in, custody, nil)
		// Never revoke the candidate while an uncertain publication may have
		// made it the only valid session. Cancel must acknowledge old custody.
		loggedOut := false
		if custodyErr == nil {
			loggedOut = revokeBootstrapSession(token)
		}
		terminal := "fail"
		if !loggedOut || custodyErr != nil || token.AccessToken == "" {
			terminal = "recovery"
		}
		_, _ = agentRenewRPC(cleanup, auth, terminal, in, reserved)
		return errorResp(503, "renewal_recovery_required", "Renewal failed; previous custody preserved or recovery required", origin)
	}
	token, err = platformGoTrueSessionForEmail(in.UserID, in.ExpectedEmail)
	if err != nil || token.AccessToken == "" || token.RefreshToken == "" || token.ExpiresIn <= 0 {
		return fail()
	}
	var verified struct {
		ID    string `json:"id"`
		Email string `json:"email"`
	}
	if agentBootstrapVerifyUser(ctx, token.AccessToken, &verified) != nil || verified.ID != in.UserID || verified.Email != in.ExpectedEmail {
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
	sealed, err := agentRenewCustody(ctx, endpoint, auth, "reseal", in, custody, &token)
	if err != nil {
		return fail()
	}
	// Once custody is durably resealed, do not revoke the valid new session on a
	// metadata-authority outage. A same-key retry only completes this receipt.
	completed, err := agentRenewRPC(ctx, auth, "complete", in, sealed)
	if err != nil {
		return errorResp(503, "renewal_metadata_recovery", "Session resealed; metadata completion required", origin)
	}
	return jsonResp(200, completed, origin)
}
