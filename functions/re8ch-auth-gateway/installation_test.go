package main

import (
	"testing"
	"time"
)

func TestInstallationDecision(t *testing.T) {
	now := time.Now()
	g := installationGrant{"org", "inst", "ns", "runtime", "uid", "edge", "target", "example.org", "example", "web", "/readyz", now.Add(time.Minute)}
	s := reviewStatus{Authenticated: true, Audiences: []string{"edge"}}
	s.User.Username = "system:serviceaccount:ns:runtime"
	s.User.UID = "uid"
	s.User.Extra = map[string][]string{"authentication.kubernetes.io/pod-uid": {"pod"}}
	if !g.permits(s, now) || g.permits(s, g.ExpiresAt) {
		t.Fatal("grant lifetime")
	}
	for _, change := range []func(*reviewStatus){
		func(r *reviewStatus) { r.User.UID = "replacement" },
		func(r *reviewStatus) { r.User.Username = "system:serviceaccount:other:runtime" },
		func(r *reviewStatus) { r.Audiences = []string{"other"} },
		func(r *reviewStatus) { r.User.Extra = nil },
		func(r *reviewStatus) { r.Authenticated = false },
	} {
		copy := s
		change(&copy)
		if g.permits(copy, now) {
			t.Fatal("invalid subject accepted")
		}
	}
}
