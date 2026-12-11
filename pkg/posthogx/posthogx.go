package posthogx

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"hash/fnv"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

var httpClient = &http.Client{Timeout: timeout()}

var captureBuffer = struct {
	sync.Mutex
	started bool
	base    string
	events  []map[string]any
}{}

type RequestEvent struct {
	Function      string
	Method        string
	Path          string
	Status        int
	StatusClass   string
	ErrorClass    string
	TraceID       string
	ErrorID       string
	ClientEventID string
	InteractionID string
	Pod           string
	Duration      time.Duration
}

func CaptureRequest(e RequestEvent) {
	if !enabled() || strings.EqualFold(e.Function, "analytics") {
		return
	}
	if dropPath(e.Path) {
		return
	}
	base := strings.TrimRight(firstNonEmpty(os.Getenv("ANALYTICS_CAPTURE_URL"), os.Getenv("QW_ANALYTICS_URL")), "/")
	if base == "" {
		return
	}
	if !sampled(e) {
		return
	}
	payload := buildRequestPayload(e)
	enqueue(base, payload)
}

func buildRequestPayload(e RequestEvent) map[string]any {
	contextID := contextID(e)
	distinctID := firstNonEmpty(contextID, "server")
	payload := map[string]any{
		"event":       "qianwen_api_request",
		"distinct_id": distinctID,
		"uuid":        firstNonEmpty(contextID, fmt.Sprintf("req-%d", time.Now().UnixNano())),
		"timestamp":   time.Now().UTC().Format(time.RFC3339Nano),
		"properties": map[string]any{
			"api_surface":             apiSurface(e.Path),
			"path_template":           e.Path,
			"status_class":            e.StatusClass,
			"error_class":             e.ErrorClass,
			"context_id":              contextID,
			"namespace":               firstNonEmpty(os.Getenv("ANALYTICS_NAMESPACE"), os.Getenv("QIANWEN_TENANT"), os.Getenv("SAAS_TENANT"), "qwen"),
			"tenant":                  firstNonEmpty(os.Getenv("SAAS_TENANT"), os.Getenv("QIANWEN_TENANT"), os.Getenv("TENANT")),
			"layer":                   firstNonEmpty(os.Getenv("SAAS_LAYER"), os.Getenv("QIANWEN_LAYER"), os.Getenv("LAYER"), os.Getenv("NODE_ENV")),
			"region":                  firstNonEmpty(os.Getenv("SAAS_REGION"), os.Getenv("QIANWEN_REGION"), os.Getenv("REGION")),
			"$process_person_profile": false,
		},
	}
	return payload
}

func dropPath(path string) bool {
	p := strings.TrimSpace(path)
	if p == "" {
		return false
	}
	exactDefaults := "/,/favicon.ico,/robots.txt,/sitemap.xml,/_region,/client-events"
	for _, exact := range csv(firstNonEmpty(os.Getenv("ANALYTICS_DROP_EXACT_PATHS"), exactDefaults)) {
		if p == exact {
			return true
		}
	}
	prefixDefaults := "/health,/live,/ready,/__internal/health,/metrics,/__edge/status,/__edge/ready,/cgi-bin,/onvif"
	for _, prefix := range csv(firstNonEmpty(os.Getenv("ANALYTICS_DROP_PATH_PREFIXES"), prefixDefaults)) {
		trimmed := strings.TrimRight(prefix, "/")
		if p == prefix || trimmed != "" && strings.HasPrefix(p, trimmed+"/") {
			return true
		}
	}
	return false
}

func csv(raw string) []string {
	parts := strings.Split(raw, ",")
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		if value := strings.TrimSpace(part); value != "" {
			out = append(out, value)
		}
	}
	return out
}

func sampled(e RequestEvent) bool {
	rate := envFloat("ANALYTICS_REQUEST_CAPTURE_SAMPLE_RATE", 1)
	if e.Status >= 500 || e.ErrorClass != "" && e.ErrorClass != "none" {
		rate = envFloat("ANALYTICS_REQUEST_CAPTURE_ERROR_SAMPLE_RATE", 1)
	}
	if rate >= 1 {
		return true
	}
	if rate <= 0 {
		return false
	}
	key := firstNonEmpty(e.TraceID, e.ClientEventID, e.InteractionID, e.Function+e.Path+fmt.Sprint(time.Now().UnixNano()))
	h := fnv.New32a()
	_, _ = h.Write([]byte(key))
	return float64(h.Sum32()%1000000)/1000000 < rate
}

func enqueue(base string, event map[string]any) {
	ensureFlusher()
	captureBuffer.Lock()
	if captureBuffer.base == "" {
		captureBuffer.base = base
	}
	if captureBuffer.base != base && len(captureBuffer.events) > 0 {
		batch := append([]map[string]any(nil), captureBuffer.events...)
		oldBase := captureBuffer.base
		captureBuffer.events = nil
		captureBuffer.base = base
		go sendBatch(oldBase, batch)
	}
	maxQueued := envInt("ANALYTICS_CAPTURE_BUFFER_MAX_EVENTS", 500)
	if maxQueued > 0 && len(captureBuffer.events) >= maxQueued {
		captureBuffer.events = captureBuffer.events[1:]
	}
	captureBuffer.events = append(captureBuffer.events, event)
	shouldFlush := len(captureBuffer.events) >= envInt("ANALYTICS_CAPTURE_BATCH_EVENTS", 25)
	captureBuffer.Unlock()
	if shouldFlush {
		flushBuffer()
	}
}

func ensureFlusher() {
	captureBuffer.Lock()
	if captureBuffer.started {
		captureBuffer.Unlock()
		return
	}
	captureBuffer.started = true
	captureBuffer.Unlock()
	go func() {
		ticker := time.NewTicker(captureFlushInterval())
		defer ticker.Stop()
		for range ticker.C {
			flushBuffer()
		}
	}()
}

func flushBuffer() {
	captureBuffer.Lock()
	if len(captureBuffer.events) == 0 || captureBuffer.base == "" {
		captureBuffer.Unlock()
		return
	}
	base := captureBuffer.base
	batch := append([]map[string]any(nil), captureBuffer.events...)
	captureBuffer.events = nil
	captureBuffer.Unlock()
	go sendBatch(base, batch)
}

func sendBatch(base string, batch []map[string]any) {
	if len(batch) == 0 {
		return
	}
	body, _ := json.Marshal(map[string]any{"batch": batch})
	post(base+"/events", body, batch)
}

func post(url string, body []byte, batch []map[string]any) {
	req, err := http.NewRequest("POST", url, bytes.NewReader(body))
	if err != nil {
		return
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "re8ch-posthogx/1.0")
	if token := strings.TrimSpace(os.Getenv("ANALYTICS_CAPTURE_TOKEN")); token != "" {
		req.Header.Set("X-Analytics-Token", token)
	}
	res, err := httpClient.Do(req)
	if err != nil || res == nil {
		requeue(batch)
		return
	}
	defer res.Body.Close()
	io.Copy(io.Discard, res.Body)
	if res.StatusCode >= 300 {
		requeue(batch)
	}
}

func requeue(batch []map[string]any) {
	if len(batch) == 0 {
		return
	}
	captureBuffer.Lock()
	defer captureBuffer.Unlock()
	maxQueued := envInt("ANALYTICS_CAPTURE_BUFFER_MAX_EVENTS", 500)
	captureBuffer.events = append(batch, captureBuffer.events...)
	if maxQueued > 0 && len(captureBuffer.events) > maxQueued {
		captureBuffer.events = captureBuffer.events[:maxQueued]
	}
}

func enabled() bool {
	return strings.EqualFold(os.Getenv("ANALYTICS_REQUEST_CAPTURE_ENABLED"), "true") ||
		strings.EqualFold(os.Getenv("POSTHOG_REQUEST_CAPTURE_ENABLED"), "true")
}

func timeout() time.Duration {
	if v := strings.TrimSpace(os.Getenv("ANALYTICS_CAPTURE_TIMEOUT_MS")); v != "" {
		if d, err := time.ParseDuration(v + "ms"); err == nil && d > 0 {
			return d
		}
	}
	return 1200 * time.Millisecond
}

func captureFlushInterval() time.Duration {
	if v := strings.TrimSpace(os.Getenv("ANALYTICS_CAPTURE_FLUSH_INTERVAL_MS")); v != "" {
		if d, err := time.ParseDuration(v + "ms"); err == nil && d > 0 {
			return d
		}
	}
	return 10 * time.Second
}

func envInt(name string, fallback int) int {
	raw := strings.TrimSpace(os.Getenv(name))
	if raw == "" {
		return fallback
	}
	value, err := strconv.Atoi(raw)
	if err != nil || value <= 0 {
		return fallback
	}
	return value
}

func envFloat(name string, fallback float64) float64 {
	raw := strings.TrimSpace(os.Getenv(name))
	if raw == "" {
		return fallback
	}
	value, err := strconv.ParseFloat(raw, 64)
	if err != nil {
		return fallback
	}
	return value
}

func contextID(e RequestEvent) string {
	raw := firstNonEmpty(e.ClientEventID, e.InteractionID, e.TraceID, e.ErrorID)
	if raw == "" {
		return ""
	}
	sum := sha256.Sum256([]byte(raw))
	return "ctx-" + hex.EncodeToString(sum[:])[:24]
}

func apiSurface(path string) string {
	path = strings.TrimSpace(path)
	switch {
	case path == "":
		return "unknown"
	case strings.HasPrefix(path, "/rpc/"):
		return "rpc"
	case strings.HasPrefix(path, "/analytics/"), strings.HasPrefix(path, "/client-events"):
		return "analytics"
	case strings.HasPrefix(path, "/tasks/"):
		return "tasks"
	case strings.HasPrefix(path, "/agent/"):
		return "agent"
	case strings.HasPrefix(path, "/assets/"):
		return "assets"
	case strings.HasPrefix(path, "/other/"):
		return "generation"
	default:
		return "api"
	}
}

func firstNonEmpty(values ...string) string {
	for _, value := range values {
		if strings.TrimSpace(value) != "" {
			return strings.TrimSpace(value)
		}
	}
	return ""
}
