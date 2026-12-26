package funcmetrics

import (
	"strings"
	"testing"
)

func TestMetricLabelsStayInInfrastructureScope(t *testing.T) {
	l := labels{
		Tenant:       "qianwen",
		Layer:        "prod",
		Region:       "global",
		Function:     "qianwen-prod-api-gateway",
		Method:       "POST",
		PathTemplate: "/rpc/project_single",
		StatusClass:  "5xx",
		ErrorClass:   "server_error",
	}
	m := l.toMap()
	for _, key := range []string{"tenant", "layer", "region", "function", "method", "path_template", "status_class", "error_class"} {
		if m[key] == "" {
			t.Fatalf("missing metric label %q in %#v", key, m)
		}
	}
	for _, key := range []string{"pod", "status", "path", "trace_id", "error_id", "context_id", "user_id", "session_id", "feature", "workflow", "project_id"} {
		if _, exists := m[key]; exists {
			t.Fatalf("unexpected metric label %q in %#v", key, m)
		}
	}
}

func TestMetricPathCollapsesScannerPaths(t *testing.T) {
	for _, path := range []string{"/", "/favicon.ico", "/wp/.env", "/dev/phpinfo.php", "/cgi-bin/luci/;stok=/locale", "/onvif/device_service"} {
		if got := metricPath(path); got != "/__scanner/*" {
			t.Fatalf("metricPath(%q) = %q, want scanner bucket", path, got)
		}
	}
	if got := metricPath("/api/projects/12345678901234567890"); got != "/api/projects/:id" {
		t.Fatalf("metricPath normalized business id = %q", got)
	}
}

func TestRecordGenerationTaskFailureRendersStableMetric(t *testing.T) {
	taskMu.Lock()
	oldStats := taskStats
	taskStats = map[string]uint64{}
	taskMu.Unlock()
	defer func() {
		taskMu.Lock()
		taskStats = oldStats
		taskMu.Unlock()
	}()

	t.Setenv("QIANWEN_TENANT", "qianwen")
	t.Setenv("QIANWEN_LAYER", "prod")
	t.Setenv("QIANWEN_REGION", "global")
	RecordGenerationTaskFailure(TaskFailureEvent{
		Function:       "qianwen-prod-image-worker",
		TaskType:       "image",
		Provider:       "suchuang",
		ErrorPhase:     "provider_generate",
		ErrorOrigin:    "provider",
		ErrorCode:      "PROVIDER_GENERATE_FAILED",
		Severity:       "error",
		Retryable:      true,
		UserActionable: false,
	})

	body := Render("qianwen-prod-image-worker")
	for _, want := range []string{
		"re8ch_generation_task_failures_total",
		`task_type="image"`,
		`provider="suchuang"`,
		`error_code="provider_generate_failed"`,
		`retryable="true"`,
	} {
		if !strings.Contains(body, want) {
			t.Fatalf("metric body missing %s:\n%s", want, body)
		}
	}
}
