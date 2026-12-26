package main

import (
	"bytes"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"strings"
	"time"
)

func tokenReviewHTTPClient() *http.Client {
	pool, _ := x509.SystemCertPool()
	if pool == nil {
		pool = x509.NewCertPool()
	}
	if pem, err := os.ReadFile("/var/run/secrets/kubernetes.io/serviceaccount/ca.crt"); err == nil {
		pool.AppendCertsFromPEM(pem)
	}
	return &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{TLSClientConfig: &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}}}
}

var billingTokenReviewClient = tokenReviewHTTPClient()
var billingServiceTokenPath = "/var/run/secrets/kubernetes.io/serviceaccount/token"

func billingUsageAuthorized(provided string) bool {
	expected := strings.TrimSpace(os.Getenv("BILLING_USAGE_TOKEN"))
	if expected != "" && len(expected) == len(provided) &&
		subtle.ConstantTimeCompare([]byte(expected), []byte(provided)) == 1 {
		return true
	}
	return usageCollectorAuthorized(provided)
}

// Observations require the bound collector identity even if legacy billing
// routes still allow a static bearer.
func usageCollectorAuthorized(provided string) bool {
	if provided == "" {
		return false
	}
	host := strings.TrimSpace(os.Getenv("KUBERNETES_SERVICE_HOST"))
	port := strings.TrimSpace(os.Getenv("KUBERNETES_SERVICE_PORT_HTTPS"))
	if host == "" {
		return false
	}
	if port == "" {
		port = "443"
	}
	body, _ := json.Marshal(map[string]any{
		"apiVersion": "authentication.k8s.io/v1", "kind": "TokenReview",
		"spec": map[string]any{"token": provided, "audiences": []string{"re8ch-usage"}},
	})
	request, _ := http.NewRequest("POST", "https://"+host+":"+port+"/apis/authentication.k8s.io/v1/tokenreviews", bytes.NewReader(body))
	serviceToken, err := os.ReadFile(billingServiceTokenPath)
	if err != nil {
		return false
	}
	request.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(serviceToken)))
	request.Header.Set("Content-Type", "application/json")
	response, err := billingTokenReviewClient.Do(request)
	if err != nil {
		return false
	}
	defer response.Body.Close()
	raw, _ := io.ReadAll(io.LimitReader(response.Body, 1<<20))
	var review struct {
		Status struct {
			Authenticated bool `json:"authenticated"`
			User          struct {
				Username string `json:"username"`
			} `json:"user"`
			Audiences []string `json:"audiences"`
		} `json:"status"`
	}
	if response.StatusCode != http.StatusCreated && response.StatusCode != http.StatusOK || json.Unmarshal(raw, &review) != nil {
		return false
	}
	want := strings.TrimSpace(os.Getenv("BILLING_USAGE_SERVICE_ACCOUNT"))
	if want == "" {
		want = "system:serviceaccount:observability-ai:birfucate-metering"
	}
	audienceOK := false
	for _, audience := range review.Status.Audiences {
		audienceOK = audienceOK || audience == "re8ch-usage"
	}
	return review.Status.Authenticated && review.Status.User.Username == want && audienceOK
}
