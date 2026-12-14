package main

import (
	"strings"
	"testing"
	"time"
)

func TestJobDelegation(t *testing.T) {
	now := time.Now()
	g := jobGrant{"vendor/runtime", "42", "33", "task.yml", "actor", "delivery", "7", "customer", "project", "123", "456", "reply", now.Add(time.Minute)}
	e := jobEvidence{"vendor/runtime", "42", "33", "vendor/runtime/.github/workflows/task.yml@refs/heads/main", strings.Repeat("a", 40), "actor", "refs/heads/main", strings.Repeat("a", 40), "delivery", "7", "88", "workflow_dispatch", "github-hosted"}
	if !g.matches(e, now) || g.matches(e, g.ExpiresAt) {
		t.Fatal("invalid lifetime")
	}
	for _, mutate := range []func(*jobEvidence){
		func(c *jobEvidence) { c.ActorID = "8" }, func(c *jobEvidence) { c.Environment = "other" }, func(c *jobEvidence) { c.RepositoryID = "4" }, func(c *jobEvidence) { c.OwnerID = "other" }, func(c *jobEvidence) { c.Workflow = "fake" }, func(c *jobEvidence) { c.Event = "pull_request" }, func(c *jobEvidence) { c.Ref = "refs/heads/other" }, func(c *jobEvidence) { c.WorkflowSHA = "" }, func(c *jobEvidence) { c.Runner = "self-hosted" },
	} {
		bad := e
		mutate(&bad)
		if g.matches(bad, now) {
			t.Fatal("unbound caller accepted")
		}
	}
}
