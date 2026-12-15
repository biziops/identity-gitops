package main

import (
	"bytes"
	"encoding/json"
	"io"
	"log"
	"mime"
	"net/http"
	"net/mail"
	"net/url"
	"strings"
	"unicode/utf8"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

// Only an allowlisted projection crosses this boundary. GoTrue remains the
// authority for credential hashing, confirmation and session revocation.
type platformUser struct {
	ID               string         `json:"id"`
	Email            string         `json:"email"`
	CreatedAt        string         `json:"created_at"`
	EmailConfirmedAt *string        `json:"email_confirmed_at"`
	DeletedAt        *string        `json:"deleted_at"`
	UserMetadata     map[string]any `json:"user_metadata"`
}

func userProjection(u platformUser) map[string]any {
	name, _ := u.UserMetadata["full_name"].(string)
	return map[string]any{"id": u.ID, "email": u.Email, "displayName": name, "createdAt": u.CreatedAt, "emailConfirmed": u.EmailConfirmedAt != nil, "deleted": u.DeletedAt != nil}
}

func auditUserEmailConfirmation(actor, target, result string) {
	// UUIDs and a bounded result are sufficient for correlation. Email addresses,
	// bearer tokens and privileged credentials never cross this audit boundary.
	log.Printf("platform_user_email_confirmation actor=%s target=%s result=%s", actor, target, result)
}

func auditUserPasswordWrite(actor, target, result string) {
	// The password and email are intentionally absent. This endpoint is not
	// exposed through MCP, so credential material never enters model context.
	log.Printf("platform_user_password_write actor=%s target=%s result=%s", actor, target, result)
}
func userAdminRequest(method, path string, body any) (int, []byte) {
	key := env("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "")
	if key == "" {
		return 503, nil
	}
	var reader io.Reader
	if body != nil {
		data, _ := json.Marshal(body)
		reader = bytes.NewReader(data)
	}
	req, err := http.NewRequest(method, identityAuthBackendURL()+path, reader)
	if err != nil {
		return 503, nil
	}
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("Content-Type", "application/json")
	// Never forward privileged credentials across a redirect.
	client := *httpClient
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	res, err := client.Do(req)
	if err != nil {
		return 503, nil
	}
	defer res.Body.Close()
	data, err := io.ReadAll(io.LimitReader(res.Body, (2<<20)+1))
	if err != nil || len(data) > 2<<20 {
		return 503, nil
	}
	if res.StatusCode >= 300 {
		switch res.StatusCode {
		case 400, 422:
			var failure struct {
				Code string `json:"error_code"`
			}
			_ = json.Unmarshal(data, &failure)
			if failure.Code == "email_exists" || failure.Code == "user_already_exists" {
				return 409, nil
			}
			return 400, nil
		case 404:
			return 404, nil
		case 409:
			return 409, nil
		case 429:
			return 429, nil
		default:
			return 503, nil
		}
	}
	return res.StatusCode, data
}
func v2Users(event nuclio.Event, path string) nuclio.Response {
	origin := originOf(event)
	grant := v2PlatformSession(event)
	if grant.StatusCode != 200 {
		return grant
	}
	var session struct {
		Admin   bool   `json:"platformAdmin"`
		Subject string `json:"subject"`
	}
	if json.Unmarshal(grant.Body, &session) != nil || !session.Admin {
		return errorResp(403, "forbidden", "Platform admin session required", origin)
	}
	if strings.HasSuffix(path, "/bind-managed-email") {
		return bindManagedUserEmail(event, path, session.Subject, origin)
	}
	method := event.GetMethod()
	id := strings.TrimPrefix(path, "/v2/users")
	confirmEmail := false
	setPassword := false
	if id != "" {
		if strings.HasSuffix(id, "/confirm-email") {
			confirmEmail = true
			id = strings.TrimSuffix(id, "/confirm-email")
		} else if strings.HasSuffix(id, "/set-password") {
			setPassword = true
			id = strings.TrimSuffix(id, "/set-password")
		}
		if !strings.HasPrefix(id, "/") || !orgUserID.MatchString(id[1:]) {
			return errorResp(400, "invalid_user", "Invalid user ID", origin)
		}
		id = id[1:]
	}
	if ((confirmEmail || setPassword) && method != "POST") || (id == "" && method != "GET" && method != "POST") || (!confirmEmail && !setPassword && id != "" && method != "GET" && method != "PATCH" && method != "DELETE") {
		resp := errorResp(405, "method_not_allowed", "Unsupported user operation", origin)
		resp.Headers["Allow"] = "GET, POST, OPTIONS"
		if id != "" {
			resp.Headers["Allow"] = "GET, PATCH, DELETE, OPTIONS"
		}
		if confirmEmail || setPassword {
			resp.Headers["Allow"] = "POST, OPTIONS"
		}
		return resp
	}
	auth, _ := v2Bearer(event)
	var input struct {
		Email          *string `json:"email"`
		DisplayName    *string `json:"displayName"`
		EmailConfirmed *bool   `json:"emailConfirmed"`
		ExpectedEmail  *string `json:"expectedEmail"`
		Password       *string `json:"password"`
	}
	if method == "POST" || method == "PATCH" {
		media, _, err := mime.ParseMediaType(event.GetContentType())
		if err != nil || media != "application/json" {
			return errorResp(415, "unsupported_media_type", "Use application/json", origin)
		}
		if len(event.GetBody()) > 4096 {
			return errorResp(400, "invalid_request", "Request too large", origin)
		}
		dec := json.NewDecoder(bytes.NewReader(event.GetBody()))
		dec.DisallowUnknownFields()
		if dec.Decode(&input) != nil || dec.Decode(new(any)) != io.EOF || string(bytes.TrimSpace(event.GetBody())) == "null" {
			return errorResp(400, "invalid_request", "Invalid user request", origin)
		}
		var fields map[string]json.RawMessage
		_ = json.Unmarshal(event.GetBody(), &fields)
		for key, value := range fields {
			valid := (confirmEmail && key == "expectedEmail") || (setPassword && (key == "expectedEmail" || key == "password")) || (!confirmEmail && !setPassword && (key == "email" || key == "displayName" || (method == "POST" && key == "emailConfirmed")))
			if string(value) == "null" || !valid || (method == "PATCH" && key != "displayName") {
				return errorResp(400, "invalid_request", "Invalid user field", origin)
			}
		}
		if input.DisplayName != nil && (strings.TrimSpace(*input.DisplayName) == "" || strings.ContainsRune(*input.DisplayName, 0) || utf8.RuneCountInString(*input.DisplayName) > 80) {
			return errorResp(400, "invalid_request", "Display name must contain 1 to 80 characters", origin)
		}
		if confirmEmail || setPassword {
			if input.ExpectedEmail == nil {
				return errorResp(400, "invalid_request", "Expected email required", origin)
			}
			address, err := mail.ParseAddress(*input.ExpectedEmail)
			if err != nil || address.Address != *input.ExpectedEmail || len(*input.ExpectedEmail) > 254 || !strings.Contains(*input.ExpectedEmail, "@") {
				return errorResp(400, "invalid_request", "Valid expected email required", origin)
			}
			if setPassword && (input.Password == nil || utf8.RuneCountInString(*input.Password) < 12 || utf8.RuneCountInString(*input.Password) > 128 || strings.ContainsRune(*input.Password, 0)) {
				return errorResp(400, "invalid_request", "Password must contain 12 to 128 characters", origin)
			}
		} else if method == "POST" {
			if input.Email == nil {
				return errorResp(400, "invalid_request", "Valid email required", origin)
			}
			address, err := mail.ParseAddress(*input.Email)
			if err != nil || address.Address != *input.Email || len(*input.Email) > 254 || !strings.Contains(*input.Email, "@") {
				return errorResp(400, "invalid_request", "Valid email required", origin)
			}
		} else if input.Email != nil || input.DisplayName == nil {
			return errorResp(400, "invalid_request", "Only displayName can be updated; contact changes require user verification", origin)
		}
	}
	endpoint := "/admin/users"
	if id != "" {
		endpoint += "/" + id
	}
	var payload any
	if method == "GET" && id == "" {
		query, _ := url.Parse(event.GetURL())
		q := url.Values{}
		if query != nil {
			var parseErr error
			q, parseErr = url.ParseQuery(query.RawQuery)
			if parseErr != nil {
				return errorResp(400, "invalid_request", "Invalid pagination", origin)
			}
		}
		page, perPage := 1, 50
		for k, v := range q {
			if (k != "page" && k != "perPage") || len(v) != 1 {
				return errorResp(400, "invalid_request", "Invalid pagination", origin)
			}
			// Query content is a JSON integer, so negative string mutations
			// remain distinguishable from legitimate numeric wire values.
			var value any
			err := json.Unmarshal([]byte(v[0]), &value)
			number, numeric := value.(float64)
			if err != nil || !numeric || number < 1 || number > 10000 || number != float64(int(number)) || (k == "perPage" && number > 100) {
				return errorResp(400, "invalid_request", "Invalid pagination", origin)
			}
			if k == "page" {
				page = int(number)
			} else {
				perPage = int(number)
			}
		}
		return v2OrganizationRPC(origin, auth, "platform_users", map[string]any{"p_page": page, "p_per_page": perPage}, false)
	}
	if method == "GET" {
		return v2OrganizationRPC(origin, auth, "platform_users", map[string]any{"p_user_id": id}, false)
	}
	if confirmEmail {
		status, currentData := userAdminRequest(http.MethodGet, endpoint, nil)
		if status >= 300 {
			auditUserEmailConfirmation(session.Subject, id, "read_rejected")
			return errorResp(status, "user_request_failed", "Identity user operation failed", origin)
		}
		var current platformUser
		if json.Unmarshal(currentData, &current) != nil || current.ID != id {
			auditUserEmailConfirmation(session.Subject, id, "invalid_readback")
			return errorResp(503, "identity_unavailable", "Invalid identity response", origin)
		}
		if current.DeletedAt != nil {
			auditUserEmailConfirmation(session.Subject, id, "deleted")
			return errorResp(404, "user_not_found", "Identity user not found", origin)
		}
		if current.Email != *input.ExpectedEmail {
			auditUserEmailConfirmation(session.Subject, id, "email_mismatch")
			return errorResp(409, "email_mismatch", "Expected email does not match identity", origin)
		}
		if current.EmailConfirmedAt != nil {
			auditUserEmailConfirmation(session.Subject, id, "already_confirmed")
			return jsonResp(200, userProjection(current), origin)
		}
		status, data := userAdminRequest(http.MethodPut, endpoint, map[string]any{"email_confirm": true})
		if status >= 300 {
			auditUserEmailConfirmation(session.Subject, id, "confirm_rejected")
			return errorResp(status, "user_request_failed", "Identity user operation failed", origin)
		}
		var confirmed platformUser
		if json.Unmarshal(data, &confirmed) != nil || confirmed.ID != id || confirmed.Email != *input.ExpectedEmail || confirmed.EmailConfirmedAt == nil {
			auditUserEmailConfirmation(session.Subject, id, "invalid_confirmation")
			return errorResp(503, "identity_unavailable", "Invalid identity response", origin)
		}
		if confirmed.DeletedAt != nil {
			auditUserEmailConfirmation(session.Subject, id, "deleted_during_confirmation")
			return errorResp(404, "user_not_found", "Identity user not found", origin)
		}
		auditUserEmailConfirmation(session.Subject, id, "confirmed")
		return jsonResp(200, userProjection(confirmed), origin)
	}
	if setPassword {
		guard := v2OrganizationRPC(origin, auth, "platform_agent_password_write_allowed", map[string]any{"p_user_id": id}, false)
		var allowed bool
		if guard.StatusCode != 200 || json.Unmarshal(guard.Body, &allowed) != nil || !allowed {
			return errorResp(409, "managed_identity", "Managed agent initialization requires its bounded runtime bootstrap", origin)
		}
		status, currentData := userAdminRequest(http.MethodGet, endpoint, nil)
		if status >= 300 {
			auditUserPasswordWrite(session.Subject, id, "read_rejected")
			return errorResp(status, "user_request_failed", "Identity user operation failed", origin)
		}
		var current platformUser
		if json.Unmarshal(currentData, &current) != nil || current.ID != id {
			auditUserPasswordWrite(session.Subject, id, "invalid_readback")
			return errorResp(503, "identity_unavailable", "Invalid identity response", origin)
		}
		if current.DeletedAt != nil {
			auditUserPasswordWrite(session.Subject, id, "deleted")
			return errorResp(404, "user_not_found", "Identity user not found", origin)
		}
		if current.Email != *input.ExpectedEmail {
			auditUserPasswordWrite(session.Subject, id, "email_mismatch")
			return errorResp(409, "email_mismatch", "Expected email does not match identity", origin)
		}
		status, data := userAdminRequest(http.MethodPut, endpoint, map[string]any{"password": *input.Password})
		if status >= 300 {
			auditUserPasswordWrite(session.Subject, id, "write_rejected")
			return errorResp(status, "user_request_failed", "Identity user operation failed", origin)
		}
		var updated platformUser
		if json.Unmarshal(data, &updated) != nil || updated.ID != id || updated.Email != *input.ExpectedEmail {
			auditUserPasswordWrite(session.Subject, id, "invalid_writeback")
			return errorResp(503, "identity_unavailable", "Invalid identity response", origin)
		}
		if updated.DeletedAt != nil {
			auditUserPasswordWrite(session.Subject, id, "deleted_during_write")
			return errorResp(404, "user_not_found", "Identity user not found", origin)
		}
		auditUserPasswordWrite(session.Subject, id, "written")
		return jsonResp(200, userProjection(updated), origin)
	}
	if method == "PATCH" {
		return v2OrganizationRPC(origin, auth, "platform_user_update", map[string]any{"p_user_id": id, "p_display_name": *input.DisplayName}, false)
	}
	if method == "DELETE" {
		if id == session.Subject {
			return errorResp(409, "protected_user", "Use the personal account deletion workflow", origin)
		}
		guard := v2OrganizationRPC(origin, auth, "platform_user_delete_guard", map[string]any{"p_user_id": id}, false)
		if guard.StatusCode != 200 {
			return guard
		}
		var result struct {
			PersonalOrgs *[]string `json:"personalOrganizations"`
		}
		if json.Unmarshal(guard.Body, &result) != nil || result.PersonalOrgs == nil {
			return errorResp(503, "identity_unavailable", "Invalid deletion guard response", origin)
		}
		for _, ref := range *result.PersonalOrgs {
			if failure := organizationArchiveDependencies(event, ref, auth); failure != nil {
				return *failure
			}
		}
		payload = map[string]any{"should_soft_delete": true}
	}
	if method == "POST" {
		metadata := map[string]any{}
		if input.DisplayName != nil {
			metadata["full_name"] = strings.TrimSpace(*input.DisplayName)
		}
		confirmed := false
		if input.EmailConfirmed != nil {
			confirmed = *input.EmailConfirmed
		}
		payload = map[string]any{"email": input.Email, "role": "authenticated", "email_confirm": confirmed, "user_metadata": metadata}
	}
	status, data := userAdminRequest(method, endpoint, payload)
	if status >= 300 {
		return errorResp(status, "user_request_failed", "Identity user operation failed", origin)
	}
	if event.GetMethod() == "DELETE" {
		return jsonResp(200, map[string]any{"id": id, "deleted": true}, origin)
	}
	var user platformUser
	if json.Unmarshal(data, &user) != nil || !orgUserID.MatchString(user.ID) {
		return errorResp(503, "identity_unavailable", "Invalid identity response", origin)
	}
	status = 200
	if event.GetMethod() == "POST" {
		status = 201
		if input.EmailConfirmed != nil && *input.EmailConfirmed {
			auditUserEmailConfirmation(session.Subject, user.ID, "confirmed_at_create")
		}
	}
	return jsonResp(status, userProjection(user), origin)
}
