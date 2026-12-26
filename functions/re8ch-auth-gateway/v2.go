package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

// v2 delegates identity validation to GoTrue and only reads the reviewed
// identity projection. Legacy gateway sessions are never accepted here.
var (
	identityAuthURL         = trimSlash(env("IDENTITY_AUTH_URL", "https://db-rw.re8ch.com/auth/v1"))
	identityAuthInternalURL = trimSlash(env("IDENTITY_AUTH_INTERNAL_URL", ""))
	identityROURL           = trimSlash(env("IDENTITY_RO_URL", "https://db-ro.re8ch.com/identity/rest/v1"))
	identityRWURL           = trimSlash(env("IDENTITY_RW_URL", "https://db-rw.re8ch.com/identity/rest/v1"))
)

// identityAuthBackendURL keeps the public GoTrue issuer and browser-facing
// authorization URL stable while allowing server-side exchanges to stay on
// the cluster network. The public URL remains the fallback for local tests and
// deployments that have not configured an internal Service endpoint.
func identityAuthBackendURL() string {
	if identityAuthInternalURL != "" {
		return identityAuthInternalURL
	}
	return identityAuthURL
}

func v2Bearer(event nuclio.Event) (string, error) {
	auth := strings.TrimSpace(event.GetHeaderString("Authorization"))
	if auth == "" {
		if token := readCookie(event.GetHeaderString("Cookie"), v2AccessName); token != "" {
			auth = "Bearer " + token
		}
	}
	if !strings.HasPrefix(auth, "Bearer ") || len(strings.Fields(auth)) != 2 {
		return "", errors.New("GoTrue bearer token required")
	}
	return auth, nil
}

type identityUpstreamStatus int

func (s identityUpstreamStatus) Error() string { return fmt.Sprintf("upstream status %d", s) }

func identityValidationFailure(err error, origin string) nuclio.Response {
	var status identityUpstreamStatus
	if errors.As(err, &status) && (status == 401 || status == 403) {
		return errorResp(401, "unauthorized", "GoTrue session is not valid", origin)
	}
	return errorResp(503, "identity_unavailable", "Identity validation is temporarily unavailable", origin)
}

func v2GetJSON(endpoint, auth string, out any) error {
	req, err := http.NewRequest(http.MethodGet, endpoint, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", auth)
	req.Header.Set("Accept", "application/json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return identityUpstreamStatus(resp.StatusCode)
	}
	return json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(out)
}

func v2Me(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	auth, err := v2Bearer(event)
	if err != nil {
		return errorResp(401, "unauthorized", err.Error(), origin)
	}
	var user struct {
		ID           string         `json:"id"`
		Email        string         `json:"email"`
		Phone        string         `json:"phone"`
		UserMetadata map[string]any `json:"user_metadata"`
	}
	if err := v2GetJSON(identityAuthBackendURL()+"/user", auth, &user); err != nil || user.ID == "" {
		return identityValidationFailure(err, origin)
	}
	var memberships []struct {
		TenantRef   string `json:"tenant_ref"`
		DisplayName string `json:"display_name"`
		Role        string `json:"role"`
	}
	if err := v2GetJSON(identityROURL+"/rpc/my_organizations", auth, &memberships); err != nil {
		return errorResp(503, "identity_projection_unavailable", "Identity read replica is unavailable", origin)
	}
	var profile struct {
		Username     string `json:"username"`
		DisplayName  string `json:"displayName"`
		ContactEmail string `json:"contactEmail"`
	}
	if err := v2GetJSON(identityROURL+"/rpc/my_profile", auth, &profile); err != nil || profile.Username == "" {
		return errorResp(503, "identity_profile_unavailable", "Identity profile is unavailable", origin)
	}
	orgs := make([]organization, 0, len(memberships))
	for _, membership := range memberships {
		orgs = append(orgs, organization{
			TenantRef: membership.TenantRef, DisplayName: membership.DisplayName, Role: membership.Role,
		})
	}
	return jsonResp(200, map[string]any{"identity": map[string]any{
		"subject": user.ID, "issuer": identityAuthURL, "email": profile.ContactEmail,
		"emailVerified": profile.ContactEmail != "", "username": profile.Username,
		"phone": user.Phone, "name": profile.DisplayName, "organizations": orgs,
	}}, origin)
}

// v2CatalogContext returns the authorization facts needed by the Catalog BFF.
// The active organization is selected in Identity and is never accepted from a
// browser-provided tenant header.
func v2CatalogContext(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	auth, err := v2Bearer(event)
	if err != nil {
		return errorResp(401, "unauthorized", err.Error(), origin)
	}
	var user struct {
		ID string `json:"id"`
	}
	if err := v2GetJSON(identityAuthBackendURL()+"/user", auth, &user); err != nil || user.ID == "" {
		return identityValidationFailure(err, origin)
	}
	var contexts []struct {
		TenantRef string `json:"tenant_ref"`
		Role      string `json:"tenant_role"`
		Active    bool   `json:"is_active"`
	}
	// This VOLATILE RPC persists the first active organization under a lock.
	if err := agentBootstrapJSON(context.Background(), identityRWURL+"/rpc/my_tenant_runtime_contexts", auth, struct{}{}, &contexts); err != nil {
		return errorResp(503, "identity_projection_unavailable", "Identity organization context is unavailable", origin)
	}
	memberships := make([]map[string]any, 0, len(contexts))
	active := ""
	for _, context := range contexts {
		memberships = append(memberships, map[string]any{
			"tenantRef": context.TenantRef, "role": context.Role, "status": "active",
		})
		if context.Active {
			active = context.TenantRef
		}
	}
	if active == "" {
		return errorResp(409, "active_organization_required", "Select an active organization", origin)
	}
	return jsonResp(200, map[string]any{
		"userId": user.ID, "activeTenantRef": active, "memberships": memberships,
	}, origin)
}
