package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const sampleOccupancy = `{"eventId":"ue_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","schemaVersion":"usage.re8ch.com/v1","meter":"occupancy.tenant-workload-cpu-used","unit":"core-second","dimensions":{"durationSeconds":60,"gauge":0},"regionRef":"meter-source","serviceClass":"compute.workload.v1","sourceOperationId":"birfucate:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","tenantRef":"example","resourceRef":"example-workload","periodStart":"2026-01-01T00:00:00Z","periodEnd":"2026-01-01T00:01:00Z","observedAt":"2026-01-01T00:01:00Z","quantity":0,"pricingApplied":false,"accountingPosted":false}`

func TestOccupancyBatch(t *testing.T) {
	batch := func(row string) []byte { return []byte(`{"events":[` + row + `]}`) }
	if _, _, ok := occupancyBatch(batch(sampleOccupancy)); !ok {
		t.Fatal("zero quantity rejected")
	}
	for _, body := range []string{
		`{"events":[]}`, `{"events":[null]}`, `{"events":[` + sampleOccupancy + `],"p_source":"spoof"}`,
		string(batch(sampleOccupancy + "," + sampleOccupancy)), string(batch(sampleOccupancy)) + ` {}`,
		string(batch(strings.ReplaceAll(sampleOccupancy, "false", "true"))),
		string(batch(strings.Replace(sampleOccupancy, `"quantity":0`, `"quantity":-1`, 1))),
		string(batch(strings.Replace(sampleOccupancy, `"quantity":0`, `"quantity":"1"`, 1))),
	} {
		if _, _, ok := occupancyBatch([]byte(body)); ok {
			t.Fatal("accepted invalid batch")
		}
	}
	var rows []string
	for i := 0; i < 101; i++ {
		rows = append(rows, strings.ReplaceAll(sampleOccupancy, strings.Repeat("a", 32), fmt.Sprintf("%032x", i)))
	}
	if _, _, ok := occupancyBatch(batch(strings.Join(rows[:100], ","))); !ok {
		t.Fatal("100 observations should fit")
	}
	if _, _, ok := occupancyBatch(batch(strings.Join(rows, ","))); ok {
		t.Fatal("batch limit not enforced")
	}
}

func TestOccupancyCollectorAuthorizationAndReceipt(t *testing.T) {
	const sa = "system:serviceaccount:example:collector"
	t.Setenv("BILLING_USAGE_SERVICE_ACCOUNT", sa)
	t.Setenv("BILLING_USAGE_TOKEN", "legacy-static")
	review := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Spec struct {
				Token     string
				Audiences []string
			}
		}
		if json.NewDecoder(r.Body).Decode(&body) != nil || r.Header.Get("Authorization") != "Bearer local-reviewer" || len(body.Spec.Audiences) != 1 || body.Spec.Audiences[0] != "re8ch-usage" {
			w.WriteHeader(400)
			return
		}
		user, audience := sa, "re8ch-usage"
		switch body.Spec.Token {
		case "collector":
		case "different-audience":
			audience = "different"
		default:
			user = "unrelated"
		}
		fmt.Fprintf(w, `{"status":{"authenticated":true,"audiences":[%q],"user":{"username":%q}}}`, audience, user)
	}))
	defer review.Close()
	loc, _ := url.Parse(review.URL)
	t.Setenv("KUBERNETES_SERVICE_HOST", loc.Hostname())
	t.Setenv("KUBERNETES_SERVICE_PORT_HTTPS", loc.Port())
	oldPath, oldClient, oldURL, oldSecret := billingServiceTokenPath, billingTokenReviewClient, billingRWURL, billingSecret
	defer func() {
		billingServiceTokenPath, billingTokenReviewClient, billingRWURL, billingSecret = oldPath, oldClient, oldURL, oldSecret
	}()
	billingServiceTokenPath = filepath.Join(t.TempDir(), "reviewer")
	if err := os.WriteFile(billingServiceTokenPath, []byte("local-reviewer"), 0600); err != nil {
		t.Fatal(err)
	}
	billingTokenReviewClient = review.Client()
	billingSecret = "fixture"
	reqBody := `{"events":[` + strings.Replace(sampleOccupancy, `"quantity":0`, `"quantity":9007199254740993.123`, 1) + `]}`
	invoke := func(method, token string) int {
		req := httptest.NewRequest(method, "/v1/internal/bifurcate/occupancy-observations", strings.NewReader(reqBody))
		req.Header.Set("Authorization", "Bearer "+token)
		res := httptest.NewRecorder()
		registryHTTPHandler(res, req)
		return res.Code
	}
	billingRWURL = "http://127.0.0.1:1"
	for _, token := range []string{"", "ordinary", "different-audience", "legacy-static"} {
		if got := invoke("POST", token); got != 401 {
			t.Fatalf("denial returned %d", got)
		}
	}
	if got := invoke("GET", "collector"); got != 405 {
		t.Fatalf("method returned %d", got)
	}
	for ack, want := range map[string]int{`{"accepted":["ue_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"]}`: 201, `{"accepted":[]}`: 503, `{"accepted":["unexpected"]}`: 503} {
		rpc := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			body, _ := io.ReadAll(r.Body)
			if r.URL.Path != "/rpc/bifurcate_occupancy_observe" || r.Header.Get("Content-Profile") != "payment_api" || !strings.Contains(string(body), `"p_source":"platform-bifurcate"`) || !strings.Contains(string(body), `"p_events":[`) || !strings.Contains(string(body), "9007199254740993.123") {
				t.Error("incorrect occupancy RPC")
			}
			io.WriteString(w, ack)
		}))
		billingRWURL = rpc.URL
		got := invoke("POST", "collector")
		rpc.Close()
		if got != want {
			t.Fatalf("got %d for %s, expected %d", got, ack, want)
		}
	}
}
