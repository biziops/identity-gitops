package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"regexp"
	"strings"
	"time"
	"unicode/utf8"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

var (
	maaHash = regexp.MustCompile(`^[0-9a-f]{64}$`)
	maaErr  = errors.New("managed authorization operation unavailable")
)

// Both authorities must independently identify the same operation. Version is
// a JSON integer; SQL073 represents runtime generations and revisions as text.
type maaFence struct {
	AuthorizationID   string `json:"authorizationId"`
	Version           int64  `json:"version"`
	UserID            string `json:"userId"`
	RuntimeUID        string `json:"runtimeUID"`
	ProviderSandboxID string `json:"providerSandboxId"`
	CustodyRef        string `json:"custodyRef"`
}

type maaMeta struct {
	maaFence
	State                 string `json:"state"`
	LoginStarted          bool   `json:"loginStarted"`
	ExpectedEmail         string `json:"expectedEmail"`
	OrganizationRef       string `json:"organizationRef"`
	LoginMethod           string `json:"loginMethod"`
	AgentManaged          bool   `json:"agentManaged"`
	CreatedAt             string `json:"createdAt"`
	Deadline              string `json:"deadline"`
	StandingGrantUntil    string `json:"standingGrantUntil"`
	ExpiresAt             string `json:"expiresAt"`
	GrantExpiresAt        string `json:"grantExpiresAt"`
	AuthorizationPlanHash string `json:"authorizationPlanHash,omitempty"`
	Purpose               string `json:"purpose"`
	ActorUserID           string `json:"actorUserId"`
	PlanHash              string `json:"planHash,omitempty"`
	PlanUntil             string `json:"planUntil,omitempty"`
	PreviousRevision      string `json:"previousRevision,omitempty"`
	PreviousPlanHash      string `json:"previousPlanHash,omitempty"`
	PreviousExpiresAt     string `json:"previousExpiresAt,omitempty"`
	RuntimeGeneration     string `json:"runtimeGeneration,omitempty"`
	Revision              string `json:"revision,omitempty"`
	SessionID             string `json:"sessionId,omitempty"`
	LeaseUntil            string `json:"leaseUntil,omitempty"`
	RefreshCeiling        string `json:"refreshCeiling,omitempty"`
	RecoveryFrom          string `json:"recoveryFrom,omitempty"`
}

// Only custody observations, never the SQL metadata envelope, are submitted
// as evidence. SQL checks the exact extras for each operation under row lock.
type maaEvidence struct {
	maaFence
	State                string `json:"state"`
	RuntimeGeneration    string `json:"runtimeGeneration"`
	PlanHash             string `json:"planHash,omitempty"`
	ExpiresAt            string `json:"expiresAt,omitempty"`
	PreviousRevision     string `json:"previousRevision,omitempty"`
	PreviousPlanHash     string `json:"previousPlanHash,omitempty"`
	PreviousExpiresAt    string `json:"previousExpiresAt,omitempty"`
	Revision             string `json:"revision,omitempty"`
	SessionID            string `json:"sessionId,omitempty"`
	FencedThroughVersion *int64 `json:"fencedThroughVersion,omitempty"`
	KnownSessionsClosed  *bool  `json:"knownSessionsClosed,omitempty"`
}

func maaInput(raw []byte) (agentBootstrapInput, bool) {
	var in agentBootstrapInput
	if len(raw) > 4096 || !utf8.Valid(raw) {
		return in, false
	}
	fields := map[string]any{
		"loginMethod": &in.LoginMethod, "action": &in.Action,
		"userId": &in.UserID, "expectedEmail": &in.ExpectedEmail,
		"organizationRef": &in.OrganizationRef, "runtimeUID": &in.RuntimeUID,
		"providerSandboxId": &in.ProviderSandboxID, "agentManaged": &in.AgentManaged,
		"apply": &in.Apply, "planHash": &in.PlanHash, "idempotencyKey": &in.IdempotencyKey,
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	if t, err := d.Token(); err != nil || t != json.Delim('{') {
		return in, false
	}
	for d.More() {
		t, err := d.Token()
		k, ok := t.(string)
		dst := fields[k]
		if err != nil || !ok || dst == nil {
			return in, false
		}
		delete(fields, k)
		var v json.RawMessage
		if d.Decode(&v) != nil || bytes.Equal(v, []byte("null")) || json.Unmarshal(v, dst) != nil {
			return in, false
		}
	}
	if t, err := d.Token(); err != nil || t != json.Delim('}') || d.Decode(new(any)) != io.EOF {
		return in, false
	}
	return in, in.LoginMethod == "one-time-link" && in.OrganizationRef == "re8ch" && in.AgentManaged &&
		(in.Action == "" || in.Action == "revoke" || in.Action == "recover") &&
		orgUserID.MatchString(in.UserID) && orgUserID.MatchString(in.RuntimeUID) &&
		in.ExpectedEmail != "" && len(in.ExpectedEmail) <= 254 &&
		in.ProviderSandboxID != "" && len(in.ProviderSandboxID) <= 128 &&
		len(in.IdempotencyKey) >= 16 && len(in.IdempotencyKey) <= 128 &&
		(!in.Apply || (in.Action == "" && maaHash.MatchString(in.PlanHash)))
}

func maaTarget(in agentBootstrapInput) map[string]any {
	return map[string]any{
		"userId": in.UserID, "expectedEmail": in.ExpectedEmail, "runtimeUID": in.RuntimeUID,
		"providerSandboxId": in.ProviderSandboxID, "agentManaged": in.AgentManaged,
		"organizationRef": in.OrganizationRef, "loginMethod": in.LoginMethod, "idempotencyKey": in.IdempotencyKey,
	}
}

func (m maaMeta) valid() bool {
	return orgUserID.MatchString(m.AuthorizationID) && m.Version > 0 &&
		orgUserID.MatchString(m.UserID) && orgUserID.MatchString(m.ActorUserID) && m.ActorUserID != m.UserID &&
		orgUserID.MatchString(m.RuntimeUID) && m.CustodyRef == "credential://agent-session/"+m.RuntimeUID &&
		m.ProviderSandboxID != "" && m.ExpectedEmail != "" && m.Purpose == "managed-admin-agent" &&
		m.AgentManaged && m.OrganizationRef == "re8ch" && m.LoginMethod == "one-time-link"
}

func maaPrivateRPC(ctx context.Context, rpc string, input, output any) error {
	key := env("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "")
	if key == "" {
		return maaErr
	}
	return agentBootstrapJSON(ctx, identityRWURL+"/rpc/"+rpc, "Bearer "+key, input, output)
}

func maaWork(ctx context.Context, action, state string, m maaMeta, proof *maaEvidence) (maaMeta, error) {
	var next maaMeta
	var evidence any = struct{}{}
	if proof != nil {
		if proof.maaFence != m.maaFence {
			return next, maaErr
		}
		evidence = proof
	}
	err := maaPrivateRPC(ctx, "managed_admin_agent_work", map[string]any{
		"p_action": action, "p_authorization_id": m.AuthorizationID,
		"p_expected_version": m.Version, "p_evidence": evidence,
	}, &next)
	want := m.maaFence
	want.Version++
	if err != nil || !next.valid() || next.maaFence != want || next.ActorUserID != m.ActorUserID ||
		next.ExpectedEmail != m.ExpectedEmail || next.State != state {
		return maaMeta{}, maaErr
	}
	return next, nil
}

func maaRecovery(m maaMeta) {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	// If completion committed but its reply was lost, this CAS must lose.
	_, _ = maaWork(ctx, "recovery", "recovery", m, nil)
}

func maaCustody(ctx context.Context, endpoint, auth, action string, in agentBootstrapInput, m maaMeta, token *v2TokenResponse) (maaEvidence, error) {
	in.Action = "authorize"
	payload := map[string]any{"action": action, "target": in, "receipt": m}
	if token != nil {
		payload["session"] = token
	}
	var e maaEvidence
	err := agentBootstrapCustodyJSON(ctx, endpoint, auth, payload, &e)
	if err != nil || e.maaFence != m.maaFence {
		return maaEvidence{}, maaErr
	}
	return e, nil
}

// Only call after GoTrue /user has authenticated this exact token. The claim
// identifies the verified session; it does not grant platform authority.
func maaVerifiedSessionID(access string) string {
	parts := strings.Split(access, ".")
	if len(parts) != 3 || parts[0] == "" || parts[2] == "" {
		return ""
	}
	raw, err := base64.RawURLEncoding.DecodeString(parts[1])
	var claims struct {
		SessionID string `json:"session_id"`
	}
	if err != nil || json.Unmarshal(raw, &claims) != nil || !orgUserID.MatchString(claims.SessionID) {
		return ""
	}
	return claims.SessionID
}

func maaMintAndSeal(ctx context.Context, endpoint, human string, in agentBootstrapInput, m maaMeta) (maaMeta, error) {
	// The caller owns the successful claim-login CAS, not merely an observation
	// of login_started. No recovery or replay path may enter this function.
	token, err := platformGoTrueSessionForEmail(m.UserID, m.ExpectedEmail)
	publicationStarted := false
	defer func() {
		if !publicationStarted && token.AccessToken != "" {
			revokeBootstrapSession(token)
		}
	}()
	if err != nil || token.AccessToken == "" || token.RefreshToken == "" || token.ExpiresIn <= 0 {
		return maaMeta{}, maaErr
	}
	var user struct {
		ID    string `json:"id"`
		Email string `json:"email"`
	}
	if agentBootstrapVerifyUser(ctx, token.AccessToken, &user) != nil ||
		user.ID != m.UserID || user.Email != m.ExpectedEmail {
		return maaMeta{}, maaErr
	}
	m.SessionID = maaVerifiedSessionID(token.AccessToken)
	if m.SessionID == "" {
		return maaMeta{}, maaErr
	}
	var selected struct {
		TenantRef string `json:"tenantRef"`
		Active    bool   `json:"active"`
	}
	if agentBootstrapJSON(ctx, identityRWURL+"/rpc/select_active_organization", "Bearer "+token.AccessToken,
		map[string]string{"p_tenant_ref": "re8ch"}, &selected) != nil || !selected.Active || selected.TenantRef != "re8ch" {
		// Verified candidate has never been sent to custody.
		return maaMeta{}, maaErr
	}
	publicationStarted = true
	e, err := maaCustody(ctx, endpoint, human, "authorize-seal", in, m, &token)
	if err != nil || e.State != "sealed" || e.SessionID != m.SessionID {
		return maaMeta{}, maaErr
	}
	return maaWork(ctx, "complete", "sealed", m, &e)
}

func v2ManagedAdminAgentSession(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	if event.GetMethod() != http.MethodPost {
		return errorResp(405, "method_not_allowed", "POST required", origin)
	}
	grant := v2PlatformSession(event)
	var actor struct {
		Admin   bool   `json:"platformAdmin"`
		Subject string `json:"subject"`
	}
	auth, _ := v2Bearer(event)
	if grant.StatusCode != 200 || auth == "" || json.Unmarshal(grant.Body, &actor) != nil ||
		!actor.Admin || !orgUserID.MatchString(actor.Subject) {
		return errorResp(403, "forbidden", "Human platform owner required", origin)
	}
	in, ok := maaInput(event.GetBody())
	if !ok || in.UserID == actor.Subject {
		return errorResp(400, "invalid_request", "Invalid managed authorization target", origin)
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	conflict := func() nuclio.Response {
		return errorResp(409, "authorization_conflict", "Authorization unavailable or operation fence changed", origin)
	}
	pending := func() nuclio.Response {
		return errorResp(503, "authorization_pending", "Custody outcome not confirmed", origin)
	}
	public := func(m maaMeta) nuclio.Response {
		return jsonResp(200, map[string]any{
			"authorizationId": m.AuthorizationID, "state": m.State,
			"planHash": m.PlanHash, "expiresAt": m.ExpiresAt,
			"custodyRef": m.CustodyRef, "version": m.Version, "grantExpiresAt": m.GrantExpiresAt,
			"authorizationPlanHash": m.AuthorizationPlanHash, "runtimeGeneration": m.RuntimeGeneration,
		}, origin)
	}
	action := "plan"
	switch {
	case in.Action == "revoke":
		action = "revoke"
	case in.Apply:
		action = "apply"
	case in.Action == "recover":
		action = "status"
	}
	var m maaMeta
	if agentBootstrapJSON(ctx, identityRWURL+"/rpc/managed_admin_agent_request", auth,
		map[string]any{"p_action": action, "p_target": maaTarget(in)}, &m) != nil ||
		!m.valid() || m.ActorUserID != actor.Subject || m.UserID != in.UserID || m.ExpectedEmail != in.ExpectedEmail ||
		m.RuntimeUID != in.RuntimeUID || m.ProviderSandboxID != in.ProviderSandboxID {
		return conflict()
	}
	if in.Apply && m.PlanHash != in.PlanHash {
		return conflict()
	}
	if m.State == "revoked" || m.State == "cancelled" || m.State == "sealed" && in.Action != "revoke" {
		return public(m)
	}
	endpoint, err := managedAgentCustodyURL()
	if err != nil || env("AGENT_SESSION_CUSTODY_SERVICE_TOKEN", "") == "" || env("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "") == "" {
		return pending()
	}
	finish := func(op, work, state string) nuclio.Response {
		e, err := maaCustody(ctx, endpoint, auth, op, in, m, nil)
		if err != nil || e.State != state {
			return pending()
		}
		next, err := maaWork(ctx, work, state, m, &e)
		if err != nil {
			return conflict()
		}
		return public(next)
	}
	switch {
	case in.Action == "revoke":
		if m.State != "revoking" {
			return conflict()
		}
		return finish("authorize-revoke", "cleanup-complete", "revoked")
	case in.Action == "recover":
		phase := m.State
		if phase == "recovery" {
			phase = m.RecoveryFrom
		}
		e, err := maaCustody(ctx, endpoint, auth, "authorize-status", in, m, nil)
		if err != nil || e.State != "sealed" || !orgUserID.MatchString(e.SessionID) {
			return pending()
		}
		work := "complete"
		switch phase {
		case "refreshing":
			if e.SessionID != m.SessionID {
				return conflict()
			}
			work = "refresh-complete"
		case "login_started":
		default:
			return conflict()
		}
		next, err := maaWork(ctx, work, "sealed", m, &e)
		if err != nil {
			return conflict()
		}
		return public(next)
	case !in.Apply:
		if m.State == "planned" {
			return public(m)
		}
		if m.State != "requested" {
			return conflict()
		}
		return finish("authorize-plan", "attest-plan", "planned")
	}

	if m.State != "planned" {
		return conflict()
	}
	reserved, err := maaWork(ctx, "reserve", "reserved", m, nil)
	if err != nil || reserved.PlanHash != in.PlanHash {
		return conflict()
	}
	e, err := maaCustody(ctx, endpoint, auth, "authorize-reserve", in, reserved, nil)
	if err != nil || e.State != "reserved" {
		maaRecovery(reserved)
		return pending()
	}
	started, err := maaWork(ctx, "claim-login", "login_started", reserved, &e)
	if err != nil {
		maaRecovery(reserved)
		return pending()
	}
	sealed, err := maaMintAndSeal(ctx, endpoint, auth, in, started)
	if err != nil {
		maaRecovery(started)
		return pending()
	}
	return public(sealed)
}

// A claim can expire while another row in the same batch is in custody.
func (m maaMeta) renewableAt(now time.Time) bool {
	if !m.valid() || m.State != "refreshing" || !orgUserID.MatchString(m.SessionID) {
		return false
	}
	lease, errLease := time.Parse(time.RFC3339Nano, m.LeaseUntil)
	ceiling, errCeiling := time.Parse(time.RFC3339Nano, m.RefreshCeiling)
	grant, errGrant := time.Parse(time.RFC3339Nano, m.StandingGrantUntil)
	return errLease == nil && errCeiling == nil && errGrant == nil &&
		now.Before(lease) && lease.Before(ceiling) && !ceiling.After(grant)
}

// managedAdminAgentRenewalTick is private: the scheduler supplies its configured
// provider service Authorization header, never an inbound human Authorization
// header. The second custody credential is installed by agentBootstrapCustodyJSON.
// Both provider identities reach only the fixed private custody route, never
// the runtime guest, model process or public response.
func managedAdminAgentRenewalTick(ctx context.Context, providerServiceAuthorization string) error {
	endpoint, err := managedAgentCustodyURL()
	if err != nil || !strings.HasPrefix(providerServiceAuthorization, "Bearer ") ||
		strings.TrimSpace(strings.TrimPrefix(providerServiceAuthorization, "Bearer ")) == "" ||
		env("AGENT_SESSION_CUSTODY_SERVICE_TOKEN", "") == "" {
		return maaErr
	}
	var claims []maaMeta
	if maaPrivateRPC(ctx, "claim_managed_admin_agent_renewals", map[string]int{"p_limit": 2}, &claims) != nil ||
		len(claims) > 2 {
		return maaErr
	}
	var tickErr error
	for _, m := range claims {
		if !m.renewableAt(time.Now()) {
			tickErr = maaErr
			continue
		}
		// SQL does not return the original idempotency key. Renewal is bound
		// to the claimed authorization/version, not to a new human intent.
		in := agentBootstrapInput{
			UserID: m.UserID, ExpectedEmail: m.ExpectedEmail, RuntimeUID: m.RuntimeUID,
			ProviderSandboxID: m.ProviderSandboxID, OrganizationRef: m.OrganizationRef,
			LoginMethod: m.LoginMethod, AgentManaged: true, PlanHash: m.PlanHash,
		}
		e, err := maaCustody(ctx, endpoint, providerServiceAuthorization, "authorize-refresh", in, m, nil)
		if err == nil && e.State == "sealed" && e.SessionID == m.SessionID {
			if _, err = maaWork(ctx, "refresh-complete", "sealed", m, &e); err == nil {
				continue
			}
		}
		maaRecovery(m)
		tickErr = maaErr
	}
	return tickErr
}

// Run only in the standalone provider process with an explicit reviewed flag.
// Multiple replicas are safe because SQL claims each operation under row lock.
func maintainManagedAdminAgentSessions(ctx context.Context) {
	if env("MANAGED_ADMIN_AGENT_SESSION_WORKER", "") != "enabled" {
		return
	}
	ticker := time.NewTicker(time.Minute)
	defer ticker.Stop()
	for {
		tick, cancel := context.WithTimeout(ctx, 50*time.Second)
		key := env("IDENTITY_GOTRUE_SERVICE_ROLE_KEY", "")
		if key != "" {
			_ = managedAdminAgentExpiryTick(tick, "Bearer "+key)
			_ = managedAdminAgentRecoveryTick(tick, "Bearer "+key)
			_ = managedAdminAgentRenewalTick(tick, "Bearer "+key)
		}
		cancel()
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}
func managedAdminAgentExpiryTick(ctx context.Context, auth string) error {
	endpoint, err := managedAgentCustodyURL()
	if err != nil {
		return maaErr
	}
	var rows []maaMeta
	if maaPrivateRPC(ctx, "claim_managed_admin_agent_expiries", map[string]int{"p_limit": 2}, &rows) != nil || len(rows) > 2 {
		return maaErr
	}
	var tickErr error
	for _, m := range rows {
		if !m.valid() || m.State != "revoking" {
			return maaErr
		}
		in := agentBootstrapInput{UserID: m.UserID, ExpectedEmail: m.ExpectedEmail, RuntimeUID: m.RuntimeUID, ProviderSandboxID: m.ProviderSandboxID, OrganizationRef: m.OrganizationRef, LoginMethod: m.LoginMethod, AgentManaged: true, PlanHash: m.PlanHash}
		e, err := maaCustody(ctx, endpoint, auth, "authorize-revoke", in, m, nil)
		if err != nil {
			tickErr = maaErr
			continue
		}
		if _, err = maaWork(ctx, "cleanup-complete", "revoked", m, &e); err != nil {
			tickErr = maaErr
		}
	}
	return tickErr
}

func managedAdminAgentRecoveryTick(ctx context.Context, auth string) error {
	endpoint, err := managedAgentCustodyURL()
	if err != nil {
		return maaErr
	}
	var rows []maaMeta
	if maaPrivateRPC(ctx, "managed_admin_agent_recoveries", map[string]int{"p_limit": 2}, &rows) != nil || len(rows) > 2 {
		return maaErr
	}
	for _, m := range rows {
		if !m.valid() || (m.State != "recovery" && m.State != "login_started" && m.State != "refreshing") {
			return maaErr
		}
		in := agentBootstrapInput{UserID: m.UserID, ExpectedEmail: m.ExpectedEmail, RuntimeUID: m.RuntimeUID, ProviderSandboxID: m.ProviderSandboxID, OrganizationRef: m.OrganizationRef, LoginMethod: m.LoginMethod, AgentManaged: true, PlanHash: m.PlanHash}
		e, err := maaCustody(ctx, endpoint, auth, "authorize-status", in, m, nil)
		if err != nil || e.State != "sealed" {
			continue
		}
		work := "complete"
		if m.RecoveryFrom == "refreshing" || m.State == "refreshing" {
			work = "refresh-complete"
			if e.SessionID != m.SessionID {
				continue
			}
		} else if m.RecoveryFrom != "login_started" && m.State != "login_started" {
			continue
		}
		_, _ = maaWork(ctx, work, "sealed", m, &e)
	}
	return nil
}

func managedAgentCustodyURL() (string, error) {
	endpoint, err := agentCustodyURL()
	const old = "/internal/agent-session-custody"
	if err != nil || !strings.HasSuffix(endpoint, old) {
		return "", maaErr
	}
	return strings.TrimSuffix(endpoint, old) + "/internal/managed-agent-session-custody", nil
}

func managedAdminAgentCanonical(user string) bool {
	switch user {
	case "a5881e3d-c8ca-4662-9d0f-bd41b3e79dcd", "789281c2-4061-4e77-b9fd-39d7cec19a86",
		"01c1f48a-4dbb-41c3-b40f-91eaf95601d3", "684ba73e-9b76-4304-a596-b1b79369503c",
		"c0205824-f743-4fb2-829e-fc5787c37332", "45904ee8-df18-48f2-b5aa-0366a8631a47",
		"c5eb8c4e-b5df-4fdb-85d8-ef0efabe1f82", "8336188a-26d4-4f98-98e8-04a4afda6bd3",
		"89231e9b-a323-4034-80a3-c04e068269f7", "719d72b1-ce78-467a-9cdf-76c852ebf379",
		"53c76433-43ad-48da-9638-2d2ccc40d41e",
		"e4b90703-61bf-48b2-9ee9-31a7ef6ab33a",
		"8d212a25-9af2-4919-b929-06fa46f56908",
		"53f72ff6-8d58-4613-8fa2-267ffc473613",
		"e252f7e8-736d-4403-9e45-159e9f973a94",
		"9a232d7f-73b1-4756-8010-8a550dfca2f2",
		"663a877a-17ef-4cb6-9a57-b1745ced5d1a",
		"4601b856-91c6-4b12-a0cb-f46a0b8fc664",
		"3079dbb3-65d6-416f-bc87-cbabfa98bc2b",
		"2318e13a-4d0b-4271-8572-b85427319106",
		"9a742347-9c25-4e1b-b14b-1bb17ef12826",
		"aad4aa19-8ac3-468b-bc4d-f8ea4f343a42",
		"32b00a7b-3f51-4b94-8c51-427eb1e0b630",
		"882fecf0-ef14-4943-82ad-5f273f6bb34e",
		"1198ff79-922f-4da1-883f-939416417a7d",
		"2257ac55-eea5-4c4c-b588-2bf2becc57b1",
		"8e9bf3ec-c074-4a60-b9ee-1bb3e141095f",
		"bde3541c-e5c8-46f8-bef4-ee50323b513b",
		"a6bf7220-366e-48ff-8811-0d384ce44435",
		"da9b766f-d7ef-4e24-b8cd-d0fd621002bd",
		"5629889e-ecc9-46bb-a1dc-03d3c20ccb84",
		"7d90ffc8-5d31-44fa-b171-04ffed41a5a6",
		"2e3a41be-717b-48d2-a412-9800300f483f",
		"1bb181a5-983e-49b4-878c-315e00a93f4c",
		"ce5d883e-fc0b-428e-8ce3-0ffcd2a4417e",
		"29cb13f5-3882-4f3e-9c8a-6ff42c0f2e15",
		"7d0c36be-2526-4ba4-900d-fc010c19cc97",
		"76debf5c-859b-4e92-b121-50b227b639df",
		"e251e90b-8d2e-4fb4-90e2-5bf4d8772397",
		"becefce0-49b9-4dc5-989c-00281921a2cf",
		"006c9638-a8bc-4ddb-995d-853288814398",
		"e1bdb5cb-2417-4589-8877-b79087792ada",
		"6112af64-dd14-42a9-bf5d-0b0582d0c81d",
		"4079f1c2-69e0-4e1e-bcb8-e48bf5508810",
		"cf4a3106-80cd-4a98-814b-1528321e6dd4",
		"3a233810-2bb7-4b12-b067-cf1e48a98790",
		"841dd715-ce7e-4fdb-a12b-53fbe2b81504",
		"5cf84315-fc6e-4541-a5a8-451452e7aa2e",
		"3937f458-6105-4a6e-b00a-49344eea101e",
		"91896375-c96a-473b-9d49-6e73c33ec34b":
		return true
	}
	return false
}

// Called only after normal GoTrue /user verified the bearer. It never creates
// an ordinary entitlement ahead of the private seal/SQL completion protocol.
func managedAdminAgentPlatformSession(auth, user string, origin string) nuclio.Response {
	var admission struct {
		Authorized     bool   `json:"authorized"`
		UserID         string `json:"userId"`
		SessionID      string `json:"sessionId"`
		Role           string `json:"role"`
		ExpiresAt      string `json:"expiresAt"`
		GrantExpiresAt string `json:"grantExpiresAt"`
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if agentBootstrapJSON(ctx, identityROURL+"/rpc/my_managed_admin_agent_authorization", auth, struct{}{}, &admission) != nil {
		return errorResp(503, "session_unavailable", "Managed session authority unavailable", origin)
	}
	expiry, e := time.Parse(time.RFC3339, admission.ExpiresAt)
	grant, g := time.Parse(time.RFC3339, admission.GrantExpiresAt)
	sid := maaVerifiedSessionID(strings.TrimPrefix(auth, "Bearer "))
	if !admission.Authorized || admission.UserID != user || sid == "" || admission.SessionID != sid || admission.Role != "admin" || e != nil || g != nil || !expiry.After(time.Now()) || !grant.After(time.Now()) {
		return errorResp(403, "forbidden", "Current managed session authority required", origin)
	}
	return jsonResp(200, map[string]any{"sessionId": admission.SessionID, "subject": user, "platformAdmin": true}, origin)
}
