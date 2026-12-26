package main

import (
	"encoding/base64"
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

func TestInstallationSubject(t *testing.T) {
	g := workloadBinding{"org", "inst", "ns", "runtime", "uid", "https://issuer.example"}
	s := reviewStatus{Authenticated: true, Audiences: []string{g.audience()}}
	s.User.Username = "system:serviceaccount:ns:runtime"
	s.User.UID = "uid"
	s.User.Extra = map[string][]string{"authentication.kubernetes.io/pod-uid": {"pod"}}
	first, ok := g.principal(s)
	if !ok || len(first) != 68 {
		t.Fatal("missing subject")
	}
	s.User.Extra["authentication.kubernetes.io/pod-uid"] = []string{"replacement"}
	if next, ok := g.principal(s); !ok || next != first {
		t.Fatal("subject changed on restart")
	}
	for _, change := range []func(*reviewStatus){
		func(r *reviewStatus) { r.User.UID = "foreign" },
		func(r *reviewStatus) { r.User.Extra = nil },
		func(r *reviewStatus) { r.Audiences = []string{"service.register"} },
		func(r *reviewStatus) { r.Audiences = []string{g.audience(), "extra"} },
		func(r *reviewStatus) { r.User.Username = "system:serviceaccount:ns:foreign" },
		func(r *reviewStatus) { r.Authenticated = false },
	} {
		copy := s
		change(&copy)
		if _, ok := g.principal(copy); ok {
			t.Fatal("foreign identity accepted")
		}
	}
}

func TestInstallationPurpose(t *testing.T) {
	g := workloadBinding{Organization: "org", Installation: "inst", Issuer: "https://issuer.example"}
	raw := func(payload string) string {
		return "Bearer header." + base64.RawURLEncoding.EncodeToString([]byte(payload)) + ".signature"
	}
	if !g.matchesClaims(raw(`{"iss":"https://issuer.example","aud":["urn:biziops:installation:identity:org:inst"]}`)) {
		t.Fatal("valid claims rejected")
	}
	for _, p := range []string{
		`{"iss":"https://other.example","aud":["urn:biziops:installation:identity:org:inst"]}`,
		`{"iss":"https://issuer.example","aud":["urn:biziops:installation:identity:org:inst","extra"]}`,
		`{"iss":"https://issuer.example","aud":["service.register"]}`,
	} {
		if g.matchesClaims(raw(p)) {
			t.Fatal("foreign purpose accepted")
		}
	}
}
