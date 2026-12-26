package main

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/coreos/go-oidc/v3/oidc"
)

const jobIssuer = "https://token.actions.githubusercontent.com"
const jobAudience = "https://auth.re8ch.com/auth/v1/job-decision"

type jobGrant struct {
	Repository, RepositoryID, OwnerID, Workflow, Environment, Actor, ActorID, Consumer, RepositoryTarget, IssueID, AppID, Operation string
	ExpiresAt                                                                                                                       time.Time
}
type jobEvidence struct {
	Repository   string `json:"repository"`
	RepositoryID string `json:"repository_id"`
	OwnerID      string `json:"repository_owner_id"`
	Workflow     string `json:"workflow_ref"`
	WorkflowSHA  string `json:"workflow_sha"`
	Environment  string `json:"environment"`
	Ref          string `json:"ref"`
	SHA          string `json:"sha"`
	Actor        string `json:"actor"`
	ActorID      string `json:"actor_id"`
	RunID        string `json:"run_id"`
	Event        string `json:"event_name"`
	Runner       string `json:"runner_environment"`
}

func (g jobGrant) matches(e jobEvidence, now time.Time) bool {
	for _, s := range []string{g.Repository, g.RepositoryID, g.OwnerID, g.Workflow, g.Environment, g.Actor, g.ActorID, g.Consumer, g.RepositoryTarget, g.IssueID, g.AppID, g.Operation, e.RunID} {
		if s == "" {
			return false
		}
	}
	repositoryScope := g.IssueID == "*" && strings.HasPrefix(g.RepositoryTarget, g.Consumer+"/") && strings.Count(g.RepositoryTarget, "/") == 1 && len(g.RepositoryTarget) > len(g.Consumer)+1
	if g.IssueID == "*" && !repositoryScope {
		return false
	}
	active := now.Before(g.ExpiresAt) || (repositoryScope && g.ExpiresAt.IsZero())
	caller := e.Actor == g.Actor && e.ActorID == g.ActorID
	if repositoryScope && g.Actor == "*" && g.ActorID == "*" {
		// Dispatch authority is managed by the registered GitHub workflow and its environment.
		caller = e.Actor != "" && e.ActorID != ""
	}
	return active && e.Repository == g.Repository && e.RepositoryID == g.RepositoryID && e.OwnerID == g.OwnerID && e.Workflow == g.Repository+"/.github/workflows/"+g.Workflow+"@refs/heads/main" && e.Ref == "refs/heads/main" && e.Environment == g.Environment && caller && e.Runner == "github-hosted" && e.Event == "workflow_dispatch" && len(e.SHA) == 40 && e.WorkflowSHA == e.SHA
}

func jobDecisionHandler() http.HandlerFunc {
	keys := oidc.NewRemoteKeySet(context.Background(), jobIssuer+"/.well-known/jwks")
	verifier := oidc.NewVerifier(jobIssuer, keys, &oidc.Config{ClientID: jobAudience, SupportedSigningAlgs: []string{"RS256"}})
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		deny := func() { http.Error(w, "denied", http.StatusForbidden) }
		raw, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if !ok || len(raw) > 16384 || len(r.Header.Values("Authorization")) != 1 {
			deny()
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 6*time.Second)
		defer cancel()
		token, err := verifier.Verify(ctx, raw)
		now := time.Now()
		var e jobEvidence
		if err != nil || len(token.Audience) != 1 || token.Subject == "" || token.IssuedAt.After(now.Add(30*time.Second)) || now.Sub(token.IssuedAt) > 5*time.Minute || token.Claims(&e) != nil {
			deny()
			return
		}
		var grants []jobGrant
		if json.Unmarshal([]byte(os.Getenv("IDENTITY_JOB_GRANTS")), &grants) != nil {
			deny()
			return
		}
		var match *jobGrant
		for i := range grants {
			if grants[i].matches(e, now) {
				if match != nil {
					deny()
					return
				}
				match = &grants[i]
			}
		}
		if match == nil {
			deny()
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]string{"environment": e.Environment, "run": e.RunID, "sha": e.SHA, "consumer": match.Consumer, "repository": match.RepositoryTarget, "issue": match.IssueID, "app": match.AppID, "operation": match.Operation})
	}
}
