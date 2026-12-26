package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"regexp"
	"strings"
	"time"
)

const inputAudience = "https://auth.re8ch.com/auth/v1/workload-input-decision"

type inputScope struct {
	Tenant         string `json:"tenant"`
	Workload       string `json:"workload"`
	Revision       string `json:"revision"`
	Phase          string `json:"phase"`
	ResourceRef    string `json:"resourceRef"`
	Version        string `json:"version"`
	Operation      string `json:"operation"`
	Audience       string `json:"audience"`
	Kind           string `json:"kind"`
	Target         string `json:"target"`
	TemplateSHA256 string `json:"templateSha256"`
	Source         string `json:"source,omitempty"`
	Dockerfile     string `json:"dockerfile,omitempty"`
	SHA256         string `json:"sha256,omitempty"`
	SizeBytes      int64  `json:"sizeBytes,omitempty"`
}

type inputGrant struct {
	Scope      inputScope      `json:"scope"`
	Identity   workloadBinding `json:"identity"`
	ExpiresAt  time.Time       `json:"expiresAt"`
	SecretName string          `json:"secretName,omitempty"`
	SecretKey  string          `json:"secretKey,omitempty"`
}

type inputDecision struct {
	Allowed    bool      `json:"allowed"`
	BindingRef string    `json:"bindingRef"`
	ExpiresAt  time.Time `json:"expiresAt"`
	SecretName string    `json:"secretName,omitempty"`
	SecretKey  string    `json:"secretKey,omitempty"`
}

var (
	inputLabel   = regexp.MustCompile("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$")
	inputPath    = regexp.MustCompile("^[A-Za-z0-9._/-]{1,512}$")
	inputVersion = regexp.MustCompile("^[A-Za-z0-9._-]{1,128}$")
	inputHash    = regexp.MustCompile("^[0-9a-f]{64}$")
	inputCommit  = regexp.MustCompile("^[0-9a-f]{40}$")
	inputID      = regexp.MustCompile("^[0-9a-f]{32}$")
)

func inputRelative(s string) bool {
	return inputPath.MatchString(s) && !path.IsAbs(s) && s != "." && s != ".." && !strings.HasPrefix(s, "../") && path.Clean(s) == s
}

func (s inputScope) valid() bool {
	prefix := "binding://" + s.Tenant + "/provider/"
	if !inputLabel.MatchString(s.Tenant) || !strings.HasPrefix(s.ResourceRef, prefix) || !inputID.MatchString(strings.TrimPrefix(s.ResourceRef, prefix)) ||
		!inputVersion.MatchString(s.Version) || !inputHash.MatchString(s.TemplateSHA256) || !inputRelative(s.Target) || s.Operation != "read" || !inputRelative(s.Workload) || !strings.Contains(s.Workload, "/") {
		return false
	}
	switch s.Kind {
	case "file", "config":
		if !inputHash.MatchString(s.SHA256) || s.SizeBytes < 1 || s.SizeBytes > 1<<30 {
			return false
		}
	case "secret":
		if s.SHA256 != "" || s.SizeBytes != 0 {
			return false
		}
	default:
		return false
	}
	switch s.Phase {
	case "build":
		u, err := url.Parse(s.Source)
		return s.Audience == "harbor-supply-chain-worker" && inputCommit.MatchString(s.Revision) && inputRelative(s.Dockerfile) && err == nil && u.Scheme == "https" && u.Hostname() != "" && u.User == nil && u.RawQuery == "" && u.Fragment == "" && inputRelative(strings.TrimPrefix(u.Path, "/"))
	case "runtime":
		return s.Audience == "workload-executor" && strings.Count(s.Workload, "/") == 1 && strings.HasPrefix(s.Revision, "sha256:") && inputHash.MatchString(strings.TrimPrefix(s.Revision, "sha256:")) && s.Source == "" && s.Dockerfile == ""
	}
	return false
}

// Require exact field names and no duplicate, null or irrelevant fields. Every
// scope value is a scalar, so the canonical form can be compared key by key.
func parseInput(raw []byte) (inputScope, bool) {
	var scope inputScope
	if json.Unmarshal(raw, &scope) != nil || !scope.valid() {
		return inputScope{}, false
	}
	canonical, _ := json.Marshal(scope)
	var expected map[string]json.RawMessage
	if json.Unmarshal(canonical, &expected) != nil {
		return inputScope{}, false
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	if t, err := d.Token(); err != nil || t != json.Delim('{') {
		return inputScope{}, false
	}
	for d.More() {
		name, err := d.Token()
		var value json.RawMessage
		if err != nil || d.Decode(&value) != nil || expected[name.(string)] == nil || string(value) == "null" {
			return inputScope{}, false
		}
		delete(expected, name.(string))
	}
	return scope, len(expected) == 0
}

func inputDecisionHandler(file string, review func(*http.Request, string) (reviewStatus, bool)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		deny := func() { http.Error(w, "denied", http.StatusForbidden) }
		raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 8192))
		scope, valid := parseInput(raw)
		if err != nil || !valid || r.Method != http.MethodPost || r.URL.RawQuery != "" {
			deny()
			return
		}
		// TokenReview authenticates the signed token and bound Pod. It reports
		// intersected audiences only, so also check the full authenticated claims.
		status, ok := review(r, inputAudience)
		parts := strings.Split(strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer "), ".")
		if !ok || len(parts) != 3 {
			deny()
			return
		}
		payload, err := base64.RawURLEncoding.DecodeString(parts[1])
		var c struct {
			Issuer   string   `json:"iss"`
			Audience []string `json:"aud"`
			Exp      int64    `json:"exp"`
		}
		if err != nil || json.Unmarshal(payload, &c) != nil || len(c.Audience) != 1 || c.Audience[0] != inputAudience || !strings.HasPrefix(c.Issuer, "https://") {
			deny()
			return
		}
		// Re-read on each decision. Removing a grant revokes subsequent reads.
		data, err := os.ReadFile(file)
		var grants []inputGrant
		if err != nil || json.Unmarshal(data, &grants) != nil {
			deny()
			return
		}
		now := time.Now().UTC().Truncate(time.Second)
		until := minExpiry(now.Add(60*time.Second), time.Unix(c.Exp, 0).UTC())
		var result inputDecision
		for _, g := range grants {
			id := g.Identity
			if scope != g.Scope || id.Organization != scope.Tenant || !workloadName.MatchString(id.Installation) || c.Issuer != id.Issuer ||
				!workloadName.MatchString(id.Namespace) || !workloadName.MatchString(id.Account) || !workloadName.MatchString(id.AccountUID) ||
				!boundPod(status, inputAudience, id.Namespace, id.Account, id.AccountUID) || !now.Before(g.ExpiresAt) {
				continue
			}
			if result.Allowed {
				deny()
				return
			}
			if scope.Kind == "secret" {
				if !inputLabel.MatchString(g.SecretName) || !inputVersion.MatchString(g.SecretKey) || strings.Contains(g.SecretKey, "..") || g.SecretKey == "." {
					deny()
					return
				}
			} else if g.SecretName != "" || g.SecretKey != "" {
				deny()
				return
			}
			result = inputDecision{true, scope.ResourceRef, minExpiry(until, g.ExpiresAt.UTC().Truncate(time.Second)), g.SecretName, g.SecretKey}
		}
		if !result.Allowed || !result.ExpiresAt.After(now) {
			deny()
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(result)
	}
}

func minExpiry(a, b time.Time) time.Time {
	if a.Before(b) {
		return a
	}
	return b
}
