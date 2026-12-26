package main

import (
	"bytes"
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"io"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

type enrollmentInput struct {
	Action  string     `json:"action"`
	Tenant  string     `json:"organizationRef"`
	Subject string     `json:"userId"`
	KeyID   *string    `json:"keyId"`
	Runtime *string    `json:"runtimeUID"`
	Public  *string    `json:"publicKey"`
	Until   *time.Time `json:"validUntil"`
}

func (p enrollmentInput) valid() bool {
	if p.Tenant != "re8ch" || !orgUserID.MatchString(p.Subject) || (p.KeyID != nil && !orgUserID.MatchString(*p.KeyID)) {
		return false
	}
	if p.Action == "revoke" {
		return p.KeyID != nil && p.Runtime == nil && p.Public == nil && p.Until == nil
	}
	if !(p.Action == "request" && p.KeyID == nil || p.Action == "approve" && p.KeyID != nil) || p.Runtime == nil || !orgUserID.MatchString(*p.Runtime) || p.Public == nil || len(*p.Public) != 43 || p.Until == nil {
		return false
	}
	key, err := base64.RawURLEncoding.Strict().DecodeString(*p.Public)
	return err == nil && len(key) == ed25519.PublicKeySize
}

func agentKeyEnrollment(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	// Only explicit user credentials may initiate a key management operation.
	auth, err := v2Bearer(event)
	if err != nil || event.GetHeaderString("Authorization") == "" {
		return errorResp(401, "unauthorized", "User bearer required", origin)
	}
	var p enrollmentInput
	body := event.GetBody()
	d := json.NewDecoder(bytes.NewReader(body))
	d.DisallowUnknownFields()
	if len(body) > 2048 || d.Decode(&p) != nil || d.Decode(new(any)) != io.EOF || !p.valid() {
		return errorResp(400, "invalid_request", "Invalid enrollment", origin)
	}
	if grant := v2PlatformSession(event); grant.StatusCode != 200 {
		return grant
	}
	return v2OrganizationRPC(origin, auth, "agent_key_enrollment", map[string]any{
		"p_action": p.Action, "p_tenant": p.Tenant, "p_key": p.KeyID, "p_subject": p.Subject,
		"p_runtime": p.Runtime, "p_public": p.Public, "p_until": p.Until,
	}, false)
}
