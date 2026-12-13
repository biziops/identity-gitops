package main

import (
	"bytes"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"io"
	"net/http"
	"os"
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
	pods := s.User.Extra["authentication.kubernetes.io/pod-uid"]
	return at.Before(g.ExpiresAt) && s.Authenticated && s.Error == "" &&
		len(s.Audiences) == 1 && s.Audiences[0] == g.Audience &&
		s.User.Username == "system:serviceaccount:"+g.Namespace+":"+g.Account &&
		s.User.UID == g.AccountUID && len(pods) == 1 && pods[0] != ""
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
	auth := r.Header.Get("Authorization")
	if len(r.Header.Values("Authorization")) != 1 || !strings.HasPrefix(auth, "Bearer ") || len(auth) <= 7 || len(auth) > 8192 {
		deny()
		return
	}
	const root = "/var/run/secrets/kubernetes.io/serviceaccount/"
	ca, err := os.ReadFile(root + "ca.crt")
	pool := x509.NewCertPool()
	if err != nil || !pool.AppendCertsFromPEM(ca) {
		deny()
		return
	}
	reviewer, err := os.ReadFile(root + "token")
	if err != nil {
		deny()
		return
	}
	payload, _ := json.Marshal(map[string]any{"apiVersion": "authentication.k8s.io/v1", "kind": "TokenReview", "spec": map[string]any{"token": auth[7:], "audiences": []string{g.Audience}}})
	req, err := http.NewRequestWithContext(r.Context(), "POST", "https://kubernetes.default.svc/apis/authentication.k8s.io/v1/tokenreviews", bytes.NewReader(payload))
	if err != nil {
		deny()
		return
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(reviewer)))
	client := &http.Client{Timeout: 4 * time.Second, Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}, DisableKeepAlives: true}, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := client.Do(req)
	if err != nil {
		deny()
		return
	}
	defer resp.Body.Close()
	var result struct{ Status reviewStatus }
	if resp.StatusCode != 201 || json.NewDecoder(io.LimitReader(resp.Body, 65536)).Decode(&result) != nil || !g.permits(result.Status, time.Now()) {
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
