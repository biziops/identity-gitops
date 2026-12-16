package main

import (
	"bytes"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"regexp"
	"strings"
	"time"
)

// A deployment-controlled grant. No authority is taken from request parameters.
type installationGrant struct {
	Organization, Installation, Namespace, Account, AccountUID string
	Audience, TargetUID, Domain, Service, Class, ProbePath     string
	ExpiresAt                                                  time.Time
}

type reviewStatus struct {
	Authenticated bool
	Audiences     []string
	Error         string
	User          struct {
		Username, UID string
		Extra         map[string][]string
	}
}

func (g installationGrant) permits(s reviewStatus, at time.Time) bool {
	for _, v := range []string{g.Organization, g.Installation, g.Namespace, g.Account, g.AccountUID, g.Audience, g.TargetUID, g.Domain, g.Service, g.Class, g.ProbePath} {
		if strings.TrimSpace(v) == "" {
			return false
		}
	}
	return at.Before(g.ExpiresAt) && boundPod(s, g.Audience, g.Namespace, g.Account, g.AccountUID)
}

func boundPod(s reviewStatus, audience, namespace, account, uid string) bool {
	pods := s.User.Extra["authentication.kubernetes.io/pod-uid"]
	return s.Authenticated && s.Error == "" &&
		len(s.Audiences) == 1 && s.Audiences[0] == audience &&
		s.User.Username == "system:serviceaccount:"+namespace+":"+account &&
		s.User.UID == uid && len(pods) == 1 && pods[0] != ""
}

func installationDecision(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	deny := func() { http.Error(w, "denied", http.StatusForbidden) }
	var g installationGrant
	raw, err := os.ReadFile(os.Getenv("INSTALLATION_GRANT_FILE"))
	if err != nil || json.Unmarshal(raw, &g) != nil || g.Audience == "" {
		deny()
		return
	}
	status, ok := reviewInstallation(r, g.Audience)
	if !ok || !g.permits(status, time.Now()) {
		deny()
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"subject": []string{g.Organization, g.Installation, g.AccountUID}, "targetUID": g.TargetUID,
		"action": "service.register", "parameters": map[string]any{"domain": g.Domain, "definition": map[string]any{
			"service": g.Service, "class": g.Class, "probePath": g.ProbePath, "acceptedStatuses": []int{200}}},
	})
}

func reviewInstallation(r *http.Request, audience string) (reviewStatus, bool) {
	auth := r.Header.Get("Authorization")
	if len(r.Header.Values("Authorization")) != 1 || !strings.HasPrefix(auth, "Bearer ") || len(auth) <= 7 || len(auth) > 8192 {
		return reviewStatus{}, false
	}
	const root = "/var/run/secrets/kubernetes.io/serviceaccount/"
	ca, err := os.ReadFile(root + "ca.crt")
	pool := x509.NewCertPool()
	if err != nil || !pool.AppendCertsFromPEM(ca) {
		return reviewStatus{}, false
	}
	reviewer, err := os.ReadFile(root + "token")
	if err != nil {
		return reviewStatus{}, false
	}
	payload, _ := json.Marshal(map[string]any{"apiVersion": "authentication.k8s.io/v1", "kind": "TokenReview", "spec": map[string]any{"token": auth[7:], "audiences": []string{audience}}})
	req, err := http.NewRequestWithContext(r.Context(), "POST", "https://kubernetes.default.svc/apis/authentication.k8s.io/v1/tokenreviews", bytes.NewReader(payload))
	if err != nil {
		return reviewStatus{}, false
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(reviewer)))
	client := &http.Client{Timeout: 4 * time.Second, Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}, DisableKeepAlives: true}, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		return reviewStatus{}, false
	}
	defer resp.Body.Close()
	var result struct{ Status reviewStatus }
	if resp.StatusCode != 201 || json.NewDecoder(io.LimitReader(resp.Body, 65536)).Decode(&result) != nil {
		return reviewStatus{}, false
	}

	return result.Status, true
}

// This separately reviewed identity binding carries no registration or user authority.
type workloadBinding struct {
	Organization, Installation, Namespace, Account, AccountUID, Issuer string
}

var workloadName = regexp.MustCompile("^[a-z0-9][a-z0-9.-]{0,62}$")

func (g workloadBinding) audience() string {
	return "urn:biziops:installation:identity:" + g.Organization + ":" + g.Installation
}

func (g workloadBinding) principal(s reviewStatus) (string, bool) {
	for _, name := range []string{g.Organization, g.Installation, g.Namespace, g.Account, g.AccountUID} {
		if !workloadName.MatchString(name) {
			return "", false
		}
	}
	if !strings.HasPrefix(g.Issuer, "https://") || len(g.Issuer) <= 8 || !boundPod(s, g.audience(), g.Namespace, g.Account, g.AccountUID) {
		return "", false
	}
	// The local API server authenticates projected identities. A Pod replacement
	// preserves the subject; a ServiceAccount replacement requires fresh review.
	data, _ := json.Marshal([]string{g.Issuer, g.Organization, g.Installation, g.AccountUID})
	return fmt.Sprintf("svc:%x", sha256.Sum256(data)), true
}

// TokenReview authenticates the original token. Check its signed issuer and
// full audience as well: TokenReview reports only the requested intersection.
func (g workloadBinding) matchesClaims(header string) bool {
	parts := strings.Split(strings.TrimPrefix(header, "Bearer "), ".")
	if len(parts) != 3 || len(header) > 8192 {
		return false
	}
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	var claims struct {
		Issuer   string   `json:"iss"`
		Audience []string `json:"aud"`
	}
	return err == nil && json.Unmarshal(payload, &claims) == nil && claims.Issuer == g.Issuer && len(claims.Audience) == 1 && claims.Audience[0] == g.audience()
}

func installationIdentity(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	var binding workloadBinding
	raw, err := os.ReadFile(os.Getenv("INSTALLATION_IDENTITY_FILE"))
	if err != nil || json.Unmarshal(raw, &binding) != nil || r.ContentLength != 0 || r.URL.RawQuery != "" || !binding.matchesClaims(r.Header.Get("Authorization")) {
		http.Error(w, "denied", http.StatusForbidden)
		return
	}
	status, ok := reviewInstallation(r, binding.audience())
	subject, allowed := binding.principal(status)
	if !ok || !allowed {
		http.Error(w, "denied", http.StatusForbidden)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]string{"issuer": binding.Issuer, "accountUID": binding.AccountUID, "organization": binding.Organization, "installation": binding.Installation, "serviceSubject": subject})
}
