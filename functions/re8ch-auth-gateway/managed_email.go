package main

import (
	"crypto/sha256"
	"encoding/json"
	"log"
	"mime"
	"net/http"
	"net/mail"
	"strings"
	"sync"
	"unicode"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

// GoTrue's admin update does not support a version precondition. Serialize
// competing assignments here and reject any preexisting different address.
var managedEmailLocks [64]sync.Mutex

// v2Users checks the platform session before dispatch. The administrator
// attests the mailbox allocation. The reference alone grants no authority.
func bindManagedUserEmail(event nuclio.Event, path, actor, origin string) nuclio.Response {
	fail := func(status int, code string) nuclio.Response {
		return errorResp(status, code, "Managed mailbox assignment failed", origin)
	}
	if event.GetMethod() != http.MethodPost {
		resp := fail(405, "method_not_allowed")
		resp.Headers["Allow"] = "POST, OPTIONS"
		return resp
	}
	id := strings.TrimSuffix(strings.TrimPrefix(path, "/v2/users/"), "/bind-managed-email")
	if !orgUserID.MatchString(id) || !orgUserID.MatchString(actor) {
		return fail(400, "invalid_user")
	}
	if strings.EqualFold(id, actor) {
		return fail(403, "self_assignment_forbidden")
	}
	media, _, e := mime.ParseMediaType(event.GetContentType())
	if e != nil || media != "application/json" {
		return fail(415, "unsupported_media_type")
	}
	var d map[string]string
	if len(event.GetBody()) > 4096 || json.Unmarshal(event.GetBody(), &d) != nil || len(d) != 2 {
		return fail(400, "invalid_request")
	}
	email, ref := d["expectedEmail"], d["mailboxRef"]
	addr, e := mail.ParseAddress(email)
	if e != nil || addr.Address != email || len(email) > 254 || ref == "" || len(ref) > 1024 || strings.TrimSpace(ref) != ref || strings.IndexFunc(ref, unicode.IsControl) >= 0 {
		return fail(400, "invalid_request")
	}
	if domain := env("IDENTITY_MANAGED_EMAIL_DOMAIN", ""); domain != "" && !strings.EqualFold(email[strings.LastIndexByte(email, '@')+1:], domain) {
		return fail(403, "domain_not_managed")
	}
	fingerprint := sha256.Sum256([]byte(ref))
	audit := func(result string) {
		log.Printf("platform_managed_email actor=%s target=%s mailbox_sha256=%x result=%s", actor, id, fingerprint, result)
	}
	audit("requested")
	outcome := "rejected"
	defer func() { audit(outcome) }()
	key := sha256.Sum256([]byte(strings.ToLower(id)))
	lock := &managedEmailLocks[key[0]%64]
	lock.Lock()
	defer lock.Unlock()
	endpoint := "/admin/users/" + id
	read := func() (platformUser, int) {
		var u platformUser
		status, data := userAdminRequest(http.MethodGet, endpoint, nil)
		if status >= 300 {
			return u, status
		}
		if json.Unmarshal(data, &u) != nil || u.ID != id {
			return u, 503
		}
		if u.DeletedAt != nil {
			return u, 404
		}
		return u, 200
	}
	u, status := read()
	if status != 200 {
		return fail(status, "user_request_failed")
	}
	if u.Email != "" && !strings.EqualFold(u.Email, email) {
		return fail(409, "different_email_bound")
	}
	if u.Email == "" || u.EmailConfirmedAt == nil {
		patch := map[string]any{"email_confirm": true}
		if u.Email == "" {
			patch["email"] = email
		}
		status, _ = userAdminRequest(http.MethodPut, endpoint, patch)
		if status >= 300 {
			return fail(status, "user_request_failed")
		}
		outcome = "readback_failed"
		u, status = read()
		if status != 200 || !strings.EqualFold(u.Email, email) || u.EmailConfirmedAt == nil {
			return fail(503, "identity_readback_failed")
		}
		outcome = "assigned"
	} else {
		outcome = "already_assigned"
	}
	return jsonResp(200, map[string]any{"userId": u.ID, "email": u.Email, "mailboxRef": ref, "bound": true, "verified": true}, origin)
}
