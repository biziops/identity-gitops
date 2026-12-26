package sentryx

import (
	"errors"
	"testing"
	"time"

	"github.com/getsentry/sentry-go"
)

func TestShouldCaptureDropsProbePaths(t *testing.T) {
	for _, path := range []string{"/", "/favicon.ico", "/robots.txt", "/sitemap.xml", "/_region", "/client-events", "/health", "/metrics", "/__edge/status", "/cgi-bin/luci/x", "/onvif/device_service"} {
		t.Run(path, func(t *testing.T) {
			if shouldCapture(Event{Path: path, Status: 502, ErrorClass: "server"}) {
				t.Fatalf("expected %s to be dropped", path)
			}
		})
	}
}

func TestShouldCaptureKeepsBusinessErrors(t *testing.T) {
	for _, event := range []Event{
		{Path: "/other/ossSts", Status: 502, ErrorClass: "server"},
		{Path: "/other/loginPhone", Err: errors.New("upstream failed")},
	} {
		if !shouldCapture(event) {
			t.Fatalf("expected business error to be captured: %+v", event)
		}
	}
}

func TestShouldCaptureTaskFailuresBySignal(t *testing.T) {
	if shouldCapture(Event{
		TaskKey:        "task-1",
		TaskType:       "image",
		ErrorOrigin:    "user_input",
		ErrorCode:      "CONTENT_POLICY_REJECTED",
		UserActionable: true,
		Err:            errors.New("content policy"),
	}) {
		t.Fatal("expected user-actionable content policy task failure to stay out of Sentry")
	}

	if !shouldCapture(Event{
		TaskKey:     "task-2",
		TaskType:    "video",
		ErrorOrigin: "network",
		ErrorCode:   "DNS_TIMEOUT",
		Err:         errors.New("lookup api.vidu.cn: i/o timeout"),
	}) {
		t.Fatal("expected network task failure to be captured")
	}

	if !shouldCapture(Event{
		TaskKey:        "task-3",
		TaskType:       "image",
		ErrorOrigin:    "provider",
		ErrorCode:      "PROVIDER_GENERATE_FAILED",
		RetryExhausted: true,
		Err:            errors.New("suchuang failed: generate image failed"),
	}) {
		t.Fatal("expected retry-exhausted provider failure to be captured")
	}
}

func TestNewEventBuildsIsolatedMaps(t *testing.T) {
	event := newEvent(Event{
		Function:       "image-worker",
		Method:         "POST",
		Path:           "/tasks/image",
		Status:         500,
		StatusClass:    "5xx",
		ErrorClass:     "server",
		TraceID:        "trace-1",
		ErrorID:        "error-1",
		Pod:            "pod-1",
		Duration:       1200 * time.Millisecond,
		TaskKey:        "task-1",
		TaskType:       "image",
		Provider:       "provider-a",
		ErrorCode:      "PROVIDER_EMPTY_RESULT",
		ErrorPhase:     "callback",
		ErrorOrigin:    "provider",
		Severity:       "critical",
		Retryable:      true,
		UserActionable: false,
		RetryExhausted: true,
		Fingerprint:    "fp-1",
		Err:            errors.New("provider failed"),
	})

	if event.Tags == nil || event.Contexts == nil || event.Extra == nil {
		t.Fatal("expected sentry event maps to be initialized")
	}
	if event.Tags["function"] != "image-worker" || event.Tags["provider"] != "provider-a" {
		t.Fatalf("missing expected tags: %+v", event.Tags)
	}
	if event.Contexts["task_error"]["retry_exhausted"] != true {
		t.Fatalf("missing task context: %+v", event.Contexts["task_error"])
	}
	if got := event.Extra["duration_ms"]; got != int64(1200) {
		t.Fatalf("duration_ms = %v, want 1200", got)
	}
	if len(event.Fingerprint) != 5 {
		t.Fatalf("fingerprint = %+v, want 5 parts", event.Fingerprint)
	}
	if len(event.Exception) == 0 {
		t.Fatal("expected exception to be attached")
	}
}

func TestSendDoesNotPanicWhenCurrentScopeIsZeroValue(t *testing.T) {
	sentry.ConfigureScope(func(scope *sentry.Scope) {
		*scope = sentry.Scope{}
	})
	defer sentry.ConfigureScope(func(scope *sentry.Scope) {
		scope.Clear()
	})

	send(Event{
		Function:    "api-core",
		Method:      "GET",
		Path:        "/boom",
		Status:      500,
		StatusClass: "5xx",
		ErrorClass:  "server",
		Message:     "boom",
	})
}
