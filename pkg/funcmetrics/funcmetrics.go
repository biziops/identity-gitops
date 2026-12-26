package funcmetrics

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"

	"re8ch/pkg/posthogx"
	"re8ch/pkg/sentryx"
)

var (
	startedAt = time.Now()
	podName   = firstNonEmpty(os.Getenv("HOSTNAME"), os.Getenv("POD_NAME"), "unknown")
	buckets   = []float64{0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10, 30, 60}
	statsMu   sync.Mutex
	stats     = map[string]*series{}
	taskMu    sync.Mutex
	taskStats = map[string]uint64{}
)

type series struct {
	Count   uint64
	Sum     float64
	Buckets []uint64
}

type Invocation struct {
	Function      string
	Method        string
	Path          string
	Start         time.Time
	TraceID       string
	ErrorID       string
	ClientEventID string
	InteractionID string
}

type labels struct {
	Function     string
	Method       string
	PathTemplate string
	StatusClass  string
	ErrorClass   string
	Tenant       string
	Layer        string
	Region       string
}

type TaskFailureEvent struct {
	Function       string
	TaskType       string
	Provider       string
	ErrorPhase     string
	ErrorOrigin    string
	ErrorCode      string
	Severity       string
	Retryable      bool
	UserActionable bool
}

func MaybeMetrics(function string, event nuclio.Event) (nuclio.Response, bool) {
	path := strings.Split(event.GetPath(), "?")[0]
	if path != "/metrics" {
		return nuclio.Response{}, false
	}
	body := []byte(Render(function))
	return nuclio.Response{
		StatusCode:  200,
		ContentType: "text/plain; version=0.0.4; charset=utf-8",
		Body:        body,
	}, true
}

func Start(function string, event nuclio.Event) *Invocation {
	return &Invocation{
		Function:      canonicalFunction(function),
		Method:        strings.ToUpper(firstNonEmpty(event.GetMethod(), "UNKNOWN")),
		Path:          metricPath(event.GetPath()),
		Start:         time.Now(),
		TraceID:       firstHeader(event, "X-Trace-Id", "X-Client-Trace-Id", "X-Request-Id", "X-Qianwen-Trace-Id"),
		ClientEventID: firstHeader(event, "X-Client-Event-Id"),
		InteractionID: firstHeader(event, "X-Client-Interaction-Id"),
	}
}

func (inv *Invocation) Finish(result interface{}, err error, recovered interface{}) {
	if inv == nil {
		return
	}
	duration := time.Since(inv.Start)
	status, appCode, message, responseErrorID := responseDetails(result)
	if inv.ErrorID == "" {
		inv.ErrorID = responseErrorID
	}
	errorClass := classifyError(status, appCode, err, recovered)
	l := labels{
		Function:     inv.Function,
		Method:       inv.Method,
		PathTemplate: inv.Path,
		StatusClass:  statusClass(status),
		ErrorClass:   errorClass,
		Tenant:       semanticEnv("SAAS_TENANT", "QIANWEN_TENANT", "TENANT", "tenant"),
		Layer:        semanticEnv("SAAS_LAYER", "QIANWEN_LAYER", "LAYER", "NODE_ENV"),
		Region:       semanticEnv("SAAS_REGION", "QIANWEN_REGION", "REGION"),
	}
	sentryx.Capture(sentryx.Event{
		Function:      inv.Function,
		Method:        inv.Method,
		Path:          inv.Path,
		Status:        status,
		StatusClass:   l.StatusClass,
		ErrorClass:    errorClass,
		Message:       message,
		TraceID:       inv.TraceID,
		ErrorID:       inv.ErrorID,
		ClientEventID: inv.ClientEventID,
		InteractionID: inv.InteractionID,
		Pod:           podName,
		Duration:      duration,
		Recovered:     recovered,
		Err:           err,
	})
	posthogx.CaptureRequest(posthogx.RequestEvent{
		Function:      inv.Function,
		Method:        inv.Method,
		Path:          inv.Path,
		Status:        status,
		StatusClass:   l.StatusClass,
		ErrorClass:    errorClass,
		TraceID:       inv.TraceID,
		ErrorID:       inv.ErrorID,
		ClientEventID: inv.ClientEventID,
		InteractionID: inv.InteractionID,
		Pod:           podName,
		Duration:      duration,
	})
	key := seriesKey(l)
	seconds := duration.Seconds()
	statsMu.Lock()
	s := stats[key]
	if s == nil {
		s = &series{Buckets: make([]uint64, len(buckets)+1)}
		stats[key] = s
	}
	s.Count++
	s.Sum += seconds
	for i, b := range buckets {
		if seconds <= b {
			s.Buckets[i]++
		}
	}
	s.Buckets[len(buckets)]++
	statsMu.Unlock()
}

func Render(function string) string {
	function = canonicalFunction(function)
	var b strings.Builder
	writeMetricHeader(&b)
	base := runtimeLabels(function)
	writeGauge(&b, "re8ch_cloud_function_info", base, 1)
	writeGauge(&b, "re8ch_cloud_function_started_unixtime", base, float64(startedAt.Unix()))
	writeGauge(&b, "re8ch_cloud_function_cold_starts_total", base, 1)

	statsMu.Lock()
	keys := make([]string, 0, len(stats))
	snapshot := make(map[string]series, len(stats))
	for k, v := range stats {
		keys = append(keys, k)
		cp := series{Count: v.Count, Sum: v.Sum, Buckets: append([]uint64(nil), v.Buckets...)}
		snapshot[k] = cp
	}
	statsMu.Unlock()
	sort.Strings(keys)
	for _, key := range keys {
		l := parseSeriesKey(key)
		if l.Function == "" {
			continue
		}
		s := snapshot[key]
		base := l.toMap()
		writeCounter(&b, "re8ch_cloud_function_requests_total", base, float64(s.Count))
		if l.ErrorClass != "none" {
			writeCounter(&b, "re8ch_cloud_function_errors_total", base, float64(s.Count))
		}
		cumulative := uint64(0)
		for i, limit := range buckets {
			cumulative += s.Buckets[i]
			withLe := cloneLabels(base)
			withLe["le"] = strconv.FormatFloat(limit, 'f', -1, 64)
			writeCounter(&b, "re8ch_cloud_function_request_duration_seconds_bucket", withLe, float64(cumulative))
		}
		withInf := cloneLabels(base)
		withInf["le"] = "+Inf"
		writeCounter(&b, "re8ch_cloud_function_request_duration_seconds_bucket", withInf, float64(s.Count))
		writeCounter(&b, "re8ch_cloud_function_request_duration_seconds_sum", base, s.Sum)
		writeCounter(&b, "re8ch_cloud_function_request_duration_seconds_count", base, float64(s.Count))
	}
	taskMu.Lock()
	taskKeys := make([]string, 0, len(taskStats))
	taskSnapshot := make(map[string]uint64, len(taskStats))
	for k, v := range taskStats {
		taskKeys = append(taskKeys, k)
		taskSnapshot[k] = v
	}
	taskMu.Unlock()
	sort.Strings(taskKeys)
	for _, key := range taskKeys {
		l := parseTaskFailureKey(key)
		if l["function"] == "" {
			continue
		}
		writeCounter(&b, "re8ch_generation_task_failures_total", l, float64(taskSnapshot[key]))
	}
	return b.String()
}

func RecordGenerationTaskFailure(e TaskFailureEvent) {
	function := canonicalFunction(firstNonEmpty(e.Function, "image-worker"))
	l := map[string]string{
		"tenant":          semanticEnv("SAAS_TENANT", "QIANWEN_TENANT", "TENANT", "tenant"),
		"layer":           semanticEnv("SAAS_LAYER", "QIANWEN_LAYER", "LAYER", "NODE_ENV"),
		"region":          semanticEnv("SAAS_REGION", "QIANWEN_REGION", "REGION"),
		"function":        function,
		"task_type":       safeLabel(e.TaskType, "unknown"),
		"provider":        safeLabel(e.Provider, "unknown"),
		"error_phase":     safeLabel(e.ErrorPhase, "unknown"),
		"error_origin":    safeLabel(e.ErrorOrigin, "unknown"),
		"error_code":      safeLabel(e.ErrorCode, "unknown"),
		"severity":        safeLabel(e.Severity, "error"),
		"retryable":       boolLabel(e.Retryable),
		"user_actionable": boolLabel(e.UserActionable),
	}
	key := taskFailureKey(l)
	taskMu.Lock()
	taskStats[key]++
	taskMu.Unlock()
}

func runtimeLabels(function string) map[string]string {
	return map[string]string{
		"tenant":   semanticEnv("SAAS_TENANT", "QIANWEN_TENANT", "TENANT", "tenant"),
		"layer":    semanticEnv("SAAS_LAYER", "QIANWEN_LAYER", "LAYER", "NODE_ENV"),
		"region":   semanticEnv("SAAS_REGION", "QIANWEN_REGION", "REGION"),
		"function": function,
	}
}

func responseDetails(result interface{}) (int, int, string, string) {
	status := 200
	var body interface{}
	var headers map[string]interface{}
	switch v := result.(type) {
	case nuclio.Response:
		if v.StatusCode > 0 {
			status = v.StatusCode
		}
		body = v.Body
		headers = v.Headers
	case *nuclio.Response:
		if v != nil {
			if v.StatusCode > 0 {
				status = v.StatusCode
			}
			body = v.Body
			headers = v.Headers
		}
	default:
		body = v
	}
	appCode, message, errorID := appDetails(body)
	if errorID == "" {
		errorID = headerValue(headers, "X-Error-Id", "X-Client-Error-Id", "X-Qianwen-Error-Id")
	}
	return status, appCode, message, errorID
}

func appDetails(body interface{}) (int, string, string) {
	switch v := body.(type) {
	case []byte:
		return appDetailsBytes(v)
	case string:
		return appDetailsBytes([]byte(v))
	case map[string]any:
		return asInt(v["code"]), firstNonEmpty(asString(v["message"]), asString(v["error"])), firstNonEmpty(asString(v["errorId"]), asString(v["error_id"]))
	default:
		raw, err := json.Marshal(v)
		if err != nil || len(raw) == 0 || len(raw) > 4096 {
			return 0, "", ""
		}
		return appDetailsBytes(raw)
	}
}

func appDetailsBytes(raw []byte) (int, string, string) {
	if len(raw) == 0 || len(raw) > 4096 {
		return 0, "", ""
	}
	var obj map[string]any
	if json.Unmarshal(raw, &obj) != nil {
		return 0, "", ""
	}
	return asInt(obj["code"]), firstNonEmpty(asString(obj["message"]), asString(obj["error"])), firstNonEmpty(asString(obj["errorId"]), asString(obj["error_id"]))
}

func asInt(v interface{}) int {
	switch x := v.(type) {
	case int:
		return x
	case int64:
		return int(x)
	case float64:
		return int(x)
	case string:
		n, err := strconv.Atoi(strings.TrimSpace(x))
		if err == nil {
			return n
		}
	}
	return 0
}

func asString(v interface{}) string {
	if v == nil {
		return ""
	}
	return strings.TrimSpace(fmt.Sprint(v))
}

func classifyError(status int, appCode int, err error, recovered interface{}) string {
	switch {
	case recovered != nil:
		return "panic"
	case err != nil:
		return "handler_error"
	case status >= 500:
		return "server_error"
	case status >= 400:
		return "client_error"
	case appCode >= 500:
		return "app_server_error"
	case appCode >= 400:
		return "app_client_error"
	default:
		return "none"
	}
}

func statusClass(status int) string {
	if status <= 0 {
		return "unknown"
	}
	return fmt.Sprintf("%dxx", status/100)
}

var (
	numericSegment = regexp.MustCompile(`^[0-9]+$`)
	uuidSegment    = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)
	hashSegment    = regexp.MustCompile(`^[0-9a-fA-F]{16,}$`)
)

func metricPath(raw string) string {
	path := strings.Split(firstNonEmpty(raw, "/"), "?")[0]
	if path == "" {
		return "/"
	}
	if scannerMetricPath(path) {
		return "/__scanner/*"
	}
	parts := strings.Split(path, "/")
	for i, part := range parts {
		if part == "" {
			continue
		}
		if numericSegment.MatchString(part) || uuidSegment.MatchString(part) || hashSegment.MatchString(part) {
			parts[i] = ":id"
		}
	}
	return strings.Join(parts, "/")
}

func scannerMetricPath(path string) bool {
	p := strings.ToLower(strings.TrimSpace(path))
	if p == "" {
		return false
	}
	exact := map[string]struct{}{
		"/":            {},
		"/favicon.ico": {},
		"/robots.txt":  {},
		"/sitemap.xml": {},
	}
	if _, ok := exact[p]; ok {
		return true
	}
	prefixes := []string{"/.env", "/.git/", "/config", "/secrets", "/debug.log", "/access.log", "/server/", "/deploy/", "/cgi-bin", "/onvif"}
	for _, prefix := range prefixes {
		if strings.HasPrefix(p, prefix) {
			return true
		}
	}
	suffixes := []string{".env", "phpinfo.php", "phpversion.php", "pinfo.php", "/_environment"}
	for _, suffix := range suffixes {
		if strings.HasSuffix(p, suffix) {
			return true
		}
	}
	return false
}

func canonicalFunction(fallback string) string {
	return firstNonEmpty(os.Getenv("NUCLIO_FUNCTION_NAME"), os.Getenv("FUNCTION_NAME"), fallback, "unknown")
}

func writeMetricHeader(b *strings.Builder) {
	b.WriteString("# HELP re8ch_cloud_function_info Re8ch cloud function identity.\n")
	b.WriteString("# TYPE re8ch_cloud_function_info gauge\n")
	b.WriteString("# HELP re8ch_cloud_function_started_unixtime Unix timestamp when the function process started.\n")
	b.WriteString("# TYPE re8ch_cloud_function_started_unixtime gauge\n")
	b.WriteString("# HELP re8ch_cloud_function_cold_starts_total Function process cold starts.\n")
	b.WriteString("# TYPE re8ch_cloud_function_cold_starts_total counter\n")
	b.WriteString("# HELP re8ch_cloud_function_requests_total Function invocations by route and status.\n")
	b.WriteString("# TYPE re8ch_cloud_function_requests_total counter\n")
	b.WriteString("# HELP re8ch_cloud_function_errors_total Function invocations classified as errors.\n")
	b.WriteString("# TYPE re8ch_cloud_function_errors_total counter\n")
	b.WriteString("# HELP re8ch_cloud_function_request_duration_seconds Function invocation latency.\n")
	b.WriteString("# TYPE re8ch_cloud_function_request_duration_seconds histogram\n")
	b.WriteString("# HELP re8ch_generation_task_failures_total Structured generation task failures by stable classification.\n")
	b.WriteString("# TYPE re8ch_generation_task_failures_total counter\n")
}

func writeGauge(b *strings.Builder, name string, labels map[string]string, value float64) {
	writeSample(b, name, labels, value)
}

func writeCounter(b *strings.Builder, name string, labels map[string]string, value float64) {
	writeSample(b, name, labels, value)
}

func writeSample(b *strings.Builder, name string, labels map[string]string, value float64) {
	b.WriteString(name)
	b.WriteString(formatLabels(labels))
	b.WriteByte(' ')
	if math.IsInf(value, 1) {
		b.WriteString("+Inf")
	} else {
		b.WriteString(strconv.FormatFloat(value, 'f', -1, 64))
	}
	b.WriteByte('\n')
}

func formatLabels(labels map[string]string) string {
	if len(labels) == 0 {
		return ""
	}
	keys := make([]string, 0, len(labels))
	for k := range labels {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	b.WriteByte('{')
	for i, k := range keys {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(k)
		b.WriteString(`="`)
		b.WriteString(escapeLabel(labels[k]))
		b.WriteByte('"')
	}
	b.WriteByte('}')
	return b.String()
}

func escapeLabel(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	return strings.ReplaceAll(s, `"`, `\"`)
}

func seriesKey(l labels) string {
	return strings.Join([]string{l.Tenant, l.Layer, l.Region, l.Function, l.Method, l.PathTemplate, l.StatusClass, l.ErrorClass}, "\x00")
}

func parseSeriesKey(key string) labels {
	parts := strings.Split(key, "\x00")
	if len(parts) != 8 {
		return labels{}
	}
	return labels{Tenant: parts[0], Layer: parts[1], Region: parts[2], Function: parts[3], Method: parts[4], PathTemplate: parts[5], StatusClass: parts[6], ErrorClass: parts[7]}
}

func (l labels) toMap() map[string]string {
	return map[string]string{
		"tenant":        l.Tenant,
		"layer":         l.Layer,
		"region":        l.Region,
		"function":      l.Function,
		"method":        l.Method,
		"path_template": l.PathTemplate,
		"status_class":  l.StatusClass,
		"error_class":   l.ErrorClass,
	}
}

func cloneLabels(in map[string]string) map[string]string {
	out := make(map[string]string, len(in)+1)
	for k, v := range in {
		out[k] = v
	}
	return out
}

func firstNonEmpty(values ...string) string {
	for _, value := range values {
		if strings.TrimSpace(value) != "" {
			return strings.TrimSpace(value)
		}
	}
	return ""
}

func boolLabel(v bool) string {
	if v {
		return "true"
	}
	return "false"
}

func safeLabel(value, fallback string) string {
	value = strings.TrimSpace(strings.ToLower(value))
	value = strings.ReplaceAll(value, "-", "_")
	if value == "" {
		value = fallback
	}
	if len(value) > 80 {
		value = value[:80]
	}
	return value
}

var taskFailureLabelOrder = []string{
	"tenant",
	"layer",
	"region",
	"function",
	"task_type",
	"provider",
	"error_phase",
	"error_origin",
	"error_code",
	"severity",
	"retryable",
	"user_actionable",
}

func taskFailureKey(l map[string]string) string {
	parts := make([]string, 0, len(taskFailureLabelOrder))
	for _, key := range taskFailureLabelOrder {
		parts = append(parts, l[key])
	}
	return strings.Join(parts, "\x00")
}

func parseTaskFailureKey(key string) map[string]string {
	parts := strings.Split(key, "\x00")
	if len(parts) != len(taskFailureLabelOrder) {
		return map[string]string{}
	}
	out := map[string]string{}
	for i, label := range taskFailureLabelOrder {
		out[label] = parts[i]
	}
	return out
}

func semanticEnv(names ...string) string {
	values := make([]string, 0, len(names)+1)
	for _, name := range names {
		values = append(values, os.Getenv(name))
	}
	values = append(values, "unknown")
	return firstNonEmpty(values...)
}

func firstHeader(event nuclio.Event, names ...string) string {
	for _, name := range names {
		if value := strings.TrimSpace(event.GetHeaderString(name)); value != "" {
			return value
		}
	}
	return ""
}

func headerValue(headers map[string]interface{}, names ...string) string {
	if len(headers) == 0 {
		return ""
	}
	lower := map[string]interface{}{}
	for key, value := range headers {
		lower[strings.ToLower(key)] = value
	}
	for _, name := range names {
		if value, ok := lower[strings.ToLower(name)]; ok {
			return asString(value)
		}
	}
	return ""
}
