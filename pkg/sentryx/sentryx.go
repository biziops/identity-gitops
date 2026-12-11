package sentryx

import (
	"fmt"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/getsentry/sentry-go"
)

var (
	initOnce sync.Once
	enabled  bool
)

type Event struct {
	Function      string
	Method        string
	Path          string
	Status        int
	StatusClass   string
	ErrorClass    string
	Message       string
	TraceID       string
	ErrorID       string
	ClientEventID string
	InteractionID string
	Pod           string
	Duration      time.Duration
	Recovered     any
	Err           error

	TaskKey        string
	TaskType       string
	Provider       string
	ErrorCode      string
	ErrorPhase     string
	ErrorOrigin    string
	Severity       string
	Retryable      bool
	UserActionable bool
	Fingerprint    string
	RetryExhausted bool
}

func Capture(e Event) {
	initOnce.Do(initConfig)
	if !enabled || !shouldCapture(e) {
		return
	}
	send(e)
}

func initConfig() {
	dsn := strings.TrimSpace(os.Getenv("SENTRY_DSN"))
	if dsn == "" {
		return
	}
	err := sentry.Init(sentry.ClientOptions{
		Dsn:         dsn,
		Environment: env("SENTRY_ENVIRONMENT", env("NODE_ENV", "")),
		Release:     os.Getenv("SENTRY_RELEASE"),
		ServerName:  firstNonEmpty(os.Getenv("HOSTNAME"), os.Getenv("POD_NAME")),
		Transport:   sentry.NewHTTPSyncTransport(),
	})
	enabled = err == nil
}

func send(e Event) {
	defer func() {
		if recovered := recover(); recovered != nil {
			fmt.Fprintf(os.Stderr, "sentryx: suppressed capture panic: %v\n", recovered)
		}
	}()
	sentry.CaptureEvent(newEvent(e))
	sentry.Flush(2 * time.Second)
}

func newEvent(e Event) *sentry.Event {
	event := sentry.NewEvent()
	if event.Tags == nil {
		event.Tags = map[string]string{}
	}
	if event.Contexts == nil {
		event.Contexts = map[string]sentry.Context{}
	}
	if event.Extra == nil {
		event.Extra = map[string]any{}
	}
	event.Level = sentry.LevelError
	event.Tags["tenant"] = env("SAAS_TENANT", env("QIANWEN_TENANT", env("TENANT", "")))
	event.Tags["layer"] = env("SAAS_LAYER", env("QIANWEN_LAYER", env("LAYER", env("NODE_ENV", ""))))
	event.Tags["region"] = env("SAAS_REGION", env("QIANWEN_REGION", env("REGION", "")))
	event.Tags["function"] = e.Function
	event.Tags["pod"] = firstNonEmpty(e.Pod, os.Getenv("HOSTNAME"))
	event.Tags["method"] = e.Method
	event.Tags["path"] = e.Path
	event.Tags["status"] = strconv.Itoa(e.Status)
	event.Tags["status_class"] = e.StatusClass
	event.Tags["error_class"] = e.ErrorClass
	event.Tags["trace_id"] = e.TraceID
	event.Tags["error_id"] = e.ErrorID
	event.Tags["client_event_id"] = e.ClientEventID
	event.Tags["interaction_id"] = e.InteractionID
	event.Tags["task_type"] = e.TaskType
	event.Tags["provider"] = e.Provider
	event.Tags["error_code"] = e.ErrorCode
	event.Tags["error_phase"] = e.ErrorPhase
	event.Tags["error_origin"] = e.ErrorOrigin
	event.Tags["severity"] = e.Severity
	event.Tags["retryable"] = boolString(e.Retryable)
	event.Tags["user_actionable"] = boolString(e.UserActionable)
	if e.Fingerprint != "" {
		event.Fingerprint = []string{firstNonEmpty(e.Function, "unknown"), firstNonEmpty(e.TaskType, "unknown"), firstNonEmpty(e.Provider, "unknown"), firstNonEmpty(e.ErrorPhase, "unknown"), firstNonEmpty(e.ErrorCode, e.Fingerprint)}
	}
	event.Contexts["saas"] = map[string]any{
		"trace_id":        e.TraceID,
		"error_id":        e.ErrorID,
		"client_event_id": e.ClientEventID,
		"interaction_id":  e.InteractionID,
		"duration_ms":     e.Duration.Milliseconds(),
	}
	event.Contexts["request"] = map[string]any{
		"method": e.Method,
		"path":   e.Path,
		"status": e.Status,
	}
	if e.TaskKey != "" || e.TaskType != "" || e.ErrorCode != "" {
		event.Contexts["task_error"] = map[string]any{
			"task_key":        e.TaskKey,
			"task_type":       e.TaskType,
			"provider":        e.Provider,
			"error_code":      e.ErrorCode,
			"error_phase":     e.ErrorPhase,
			"error_origin":    e.ErrorOrigin,
			"severity":        e.Severity,
			"retryable":       e.Retryable,
			"user_actionable": e.UserActionable,
			"retry_exhausted": e.RetryExhausted,
			"fingerprint":     e.Fingerprint,
		}
	}
	event.Extra["duration_ms"] = e.Duration.Milliseconds()
	event.Extra["status_class"] = e.StatusClass

	message := firstNonEmpty(e.Message, fmt.Sprintf("%s %s returned %s", e.Method, e.Path, e.StatusClass))
	switch {
	case e.Err != nil:
		event.SetException(e.Err, -1)
		event.Message = message
	case e.Recovered != nil:
		event.SetException(fmt.Errorf("panic: %v", e.Recovered), -1)
		event.Message = message
	default:
		event.Message = message
	}
	return event
}

func shouldCapture(e Event) bool {
	if dropPath(e.Path) {
		return false
	}
	if isTaskFailure(e) {
		return shouldCaptureTaskFailure(e)
	}
	if e.Recovered != nil || e.Err != nil {
		return true
	}
	if e.Status >= 500 || strings.Contains(e.ErrorClass, "server") {
		return true
	}
	if strings.EqualFold(os.Getenv("SENTRY_CAPTURE_CLIENT_ERRORS"), "true") && e.Status >= 400 {
		return true
	}
	return false
}

func isTaskFailure(e Event) bool {
	return e.TaskKey != "" || e.TaskType != "" || e.ErrorCode != "" || e.ErrorPhase != "" || e.ErrorOrigin != ""
}

func shouldCaptureTaskFailure(e Event) bool {
	if e.Recovered != nil {
		return true
	}
	origin := strings.ToLower(strings.TrimSpace(e.ErrorOrigin))
	switch origin {
	case "internal", "infra", "config", "network":
		return true
	case "provider":
		return e.RetryExhausted || strings.EqualFold(e.Severity, "critical") || strings.EqualFold(e.ErrorCode, "PROVIDER_EMPTY_RESULT")
	case "user_input":
		return false
	default:
		return e.Err != nil && !e.UserActionable
	}
}

func boolString(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func dropPath(path string) bool {
	p := strings.ToLower(strings.TrimSpace(path))
	if p == "" {
		return false
	}
	exactDefaults := "/,/favicon.ico,/robots.txt,/sitemap.xml,/_region,/client-events"
	for _, exact := range csv(env("SENTRY_DROP_EXACT_PATHS", exactDefaults)) {
		if p == strings.ToLower(exact) {
			return true
		}
	}
	prefixDefaults := "/health,/live,/ready,/__internal/health,/metrics,/__edge/status,/__edge/ready,/cgi-bin,/onvif"
	for _, prefix := range csv(env("SENTRY_DROP_PATH_PREFIXES", prefixDefaults)) {
		trimmed := strings.TrimRight(strings.ToLower(prefix), "/")
		if p == strings.ToLower(prefix) || trimmed != "" && strings.HasPrefix(p, trimmed+"/") {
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

func env(k, d string) string {
	if v := strings.TrimSpace(os.Getenv(k)); v != "" {
		return v
	}
	return d
}

func firstNonEmpty(values ...string) string {
	for _, value := range values {
		if strings.TrimSpace(value) != "" {
			return strings.TrimSpace(value)
		}
	}
	return ""
}
