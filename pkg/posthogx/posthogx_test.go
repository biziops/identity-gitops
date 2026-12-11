package posthogx

import "testing"

func TestCaptureRequestPayloadUsesBusinessBridgeScope(t *testing.T) {
	t.Setenv("ANALYTICS_NAMESPACE", "qwen")
	t.Setenv("SAAS_TENANT", "qianwen")
	t.Setenv("SAAS_LAYER", "prod")
	t.Setenv("SAAS_REGION", "global")

	payload := buildRequestPayload(RequestEvent{
		Function:      "qianwen-prod-api-gateway",
		Method:        "POST",
		Path:          "/rpc/project_single",
		Status:        500,
		StatusClass:   "5xx",
		ErrorClass:    "server_error",
		TraceID:       "trace-raw",
		ErrorID:       "error-raw",
		ClientEventID: "client-event-raw",
		InteractionID: "interaction-raw",
		Pod:           "nuclio-qianwen-prod-api-gateway-abc",
	})

	props, ok := payload["properties"].(map[string]any)
	if !ok {
		t.Fatalf("properties type = %T", payload["properties"])
	}
	for _, key := range []string{"pod", "agent_node", "duration_ms", "trace_id", "error_id", "client_event_id", "interaction_id", "function", "method", "status", "path"} {
		if _, exists := props[key]; exists {
			t.Fatalf("unexpected infra property %q in payload: %#v", key, props)
		}
	}
	for _, key := range []string{"tenant", "namespace", "layer", "region", "api_surface", "path_template", "status_class", "error_class", "context_id"} {
		if props[key] == "" || props[key] == nil {
			t.Fatalf("missing bridge property %q in payload: %#v", key, props)
		}
	}
	if props["context_id"] == "trace-raw" || props["context_id"] == "error-raw" {
		t.Fatalf("context_id leaked a raw tracing id: %#v", props)
	}
}

func TestDropPathFiltersInfraProbes(t *testing.T) {
	for _, path := range []string{"/", "/favicon.ico", "/robots.txt", "/sitemap.xml", "/_region", "/client-events", "/health", "/health/full", "/metrics", "/__edge/status", "/__edge/status/peers", "/__edge/ready", "/cgi-bin/luci/;stok=/locale", "/onvif/device_service"} {
		if !dropPath(path) {
			t.Fatalf("expected %s to be dropped", path)
		}
	}
	if dropPath("/api/projects") {
		t.Fatal("business api path should not be dropped")
	}
}
