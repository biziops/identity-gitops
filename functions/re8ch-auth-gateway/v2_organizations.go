package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

var orgReference = regexp.MustCompile(`^[a-z0-9](?:[-a-z0-9]{0,78}[a-z0-9])?$`)
var orgUserID = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)

func v2OrganizationRPC(origin, auth, rpc string, args map[string]any, readOnly bool) nuclio.Response {
	base := identityRWURL
	if readOnly {
		base = identityROURL
	}
	body, _ := json.Marshal(args)
	req, err := http.NewRequest(http.MethodPost, base+"/rpc/"+rpc, bytes.NewReader(body))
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
	data, err := io.ReadAll(io.LimitReader(resp.Body, 2<<20+1))
	if err != nil || len(data) > 2<<20 || !json.Valid(data) {
		return errorResp(503, "identity_unavailable", "Invalid identity response", origin)
	}
	if resp.StatusCode >= 400 {
		var upstream struct {
			Code    string `json:"code"`
			Message string `json:"message"`
		}
		_ = json.Unmarshal(data, &upstream)
		status := resp.StatusCode
		if upstream.Code == "P0002" {
			status = 404
		}
		if upstream.Code == "23505" {
			status = 409
		}
		if status >= 500 {
			status = 503
			upstream.Message = "Identity service unavailable"
		}
		return errorResp(status, "organization_request_failed", upstream.Message, origin)
	}
	return jsonResp(resp.StatusCode, json.RawMessage(data), origin)
}

// Organization APIs wrap the identity authority. Resource grants, quotas and
// provisioning remain owned by tenant-control and never become identity writes.
func v2Organizations(event nuclio.Event, path string) nuclio.Response {
	origin := originOf(event)
	grant := v2PlatformSession(event)
	if grant.StatusCode != 200 {
		return grant
	}
	var session struct {
		Admin bool `json:"platformAdmin"`
	}
	if json.Unmarshal(grant.Body, &session) != nil || !session.Admin {
		return errorResp(403, "forbidden", "Platform admin session required", origin)
	}
	auth, _ := v2Bearer(event)
	method := event.GetMethod()
	suffix := strings.TrimPrefix(path, "/v2/organizations")
	parts := strings.Split(strings.Trim(suffix, "/"), "/")
	ref := ""
	if suffix != "" {
		ref = parts[0]
		if !orgReference.MatchString(ref) {
			return errorResp(400, "invalid_organization", "Invalid organization reference", origin)
		}
	}
	query, _ := url.Parse(event.GetURL())
	limit, offset := 100, 0
	if query != nil {
		if text := query.Query().Get("limit"); text != "" {
			value, err := strconv.Atoi(text)
			if err != nil || value < 1 || value > 250 {
				return errorResp(400, "invalid_pagination", "Invalid limit", origin)
			}
			limit = value
		}
		if text := query.Query().Get("offset"); text != "" {
			value, err := strconv.Atoi(text)
			if err != nil || value < 0 {
				return errorResp(400, "invalid_pagination", "Invalid offset", origin)
			}
			offset = value
		}
	}
	var input struct {
		TenantRef   string `json:"tenantRef"`
		DisplayName string `json:"displayName"`
		ParentRef   string `json:"parentRef"`
		UserID      string `json:"userId"`
		Role        string `json:"role"`
	}
	if method == http.MethodPost || method == http.MethodPatch {
		if len(event.GetBody()) > 16384 {
			return errorResp(400, "invalid_request", "Request is too large", origin)
		}
		dec := json.NewDecoder(bytes.NewReader(event.GetBody()))
		dec.DisallowUnknownFields()
		if dec.Decode(&input) != nil || dec.Decode(new(any)) != io.EOF {
			return errorResp(400, "invalid_request", "Invalid organization request", origin)
		}
	}
	switch {
	case ref == "" && method == http.MethodGet:
		return v2OrganizationRPC(origin, auth, "organization_directory", map[string]any{"p_root_ref": "admin", "p_limit": limit, "p_offset": offset}, true)
	case ref == "" && method == http.MethodPost:
		if !orgReference.MatchString(input.TenantRef) || input.DisplayName == "" {
			return errorResp(400, "invalid_request", "Organization reference and name required", origin)
		}
		if input.ParentRef == "" {
			input.ParentRef = "admin"
		}
		return v2OrganizationRPC(origin, auth, "create_child_organization", map[string]any{"p_parent_ref": input.ParentRef, "p_tenant_ref": input.TenantRef, "p_display_name": input.DisplayName}, false)
	case ref != "" && len(parts) == 1 && method == http.MethodGet:
		return v2OrganizationRPC(origin, auth, "platform_organization_get", map[string]any{"p_tenant_ref": ref}, true)
	case ref != "" && len(parts) == 1 && method == http.MethodPatch:
		if ref == "admin" {
			return errorResp(409, "protected_organization", "The Admin root is protected", origin)
		}
		if input.ParentRef != "" {
			return errorResp(400, "invalid_request", "Use the organization move workflow to change parent", origin)
		}
		return v2OrganizationRPC(origin, auth, "rename_organization", map[string]any{"p_tenant_ref": ref, "p_display_name": input.DisplayName}, false)
	case ref != "" && len(parts) == 1 && method == http.MethodDelete:
		if ref == "admin" {
			return errorResp(409, "protected_organization", "The Admin root is protected", origin)
		}
		if response := organizationArchiveDependencies(event, ref, auth); response != nil {
			return *response
		}
		return v2OrganizationRPC(origin, auth, "archive_organization", map[string]any{"p_tenant_ref": ref}, false)
	case ref != "" && len(parts) == 2 && parts[1] == "members" && method == http.MethodGet:
		return v2OrganizationRPC(origin, auth, "platform_organization_members", map[string]any{"p_tenant_ref": ref, "p_limit": limit, "p_offset": offset}, true)
	case ref != "" && len(parts) == 2 && parts[1] == "members" && method == http.MethodPost:
		if !orgUserID.MatchString(input.UserID) {
			return errorResp(400, "invalid_user", "Existing identity userId required", origin)
		}
		return v2OrganizationRPC(origin, auth, "set_organization_member", map[string]any{"p_tenant_ref": ref, "p_user_id": input.UserID, "p_role": input.Role}, false)
	case ref != "" && len(parts) == 3 && parts[1] == "members" && (method == http.MethodPatch || method == http.MethodDelete):
		if !orgUserID.MatchString(parts[2]) {
			return errorResp(400, "invalid_user", "Invalid identity userId", origin)
		}
		args := map[string]any{"p_tenant_ref": ref, "p_user_id": parts[2]}
		rpc := "remove_organization_member"
		if method == http.MethodPatch {
			rpc = "set_organization_member"
			args["p_role"] = input.Role
		}
		return v2OrganizationRPC(origin, auth, rpc, args, false)
	default:
		return errorResp(404, "not_found", "Unknown organization route", origin)
	}
}

func organizationArchiveDependencies(event nuclio.Event, ref, auth string) *nuclio.Response {
	origin := originOf(event)
	failure := func(status int, code, message string) *nuclio.Response {
		r := errorResp(status, code, message, origin)
		return &r
	}
	endpoint := strings.TrimRight(env("PLATFORM_ORG_DEPENDENCIES_URL", ""), "/")
	if endpoint == "" {
		return failure(503, "dependency_check_unavailable", "Organization resource dependency check is not configured")
	}
	req, err := http.NewRequest(http.MethodGet, endpoint+"/"+url.PathEscape(ref), nil)
	if err != nil {
		return failure(503, "dependency_check_unavailable", "Resource dependency check unavailable")
	}
	req.Header.Set("Authorization", auth)
	resp, err := httpClient.Do(req)
	if err != nil {
		return failure(503, "dependency_check_unavailable", "Resource dependency check unavailable")
	}
	defer resp.Body.Close()
	var result struct {
		TenantRef  string `json:"tenantRef"`
		CanArchive bool   `json:"canArchive"`
	}
	if resp.StatusCode != 200 || json.NewDecoder(io.LimitReader(resp.Body, 65536)).Decode(&result) != nil || result.TenantRef != ref {
		return failure(503, "dependency_check_unavailable", "Resource dependency check unavailable")
	}
	if !result.CanArchive {
		return failure(409, "organization_has_resources", "Release the organization's resources before archiving it")
	}
	return nil
}
