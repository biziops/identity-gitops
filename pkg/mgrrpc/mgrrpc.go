package mgrrpc

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"
)

type Route string

const (
	RouteRO Route = "ro"
	RouteRW Route = "rw"
)

type Client struct {
	RO     string
	RW     string
	HTTP   *http.Client
	Logger *log.Logger
}

func envRequired(key string) string {
	value := strings.TrimSpace(os.Getenv(key))
	if value == "" {
		panic("missing required env " + key)
	}
	return strings.TrimRight(value, "/")
}

func AudienceFromEnv() string {
	if value := strings.TrimSpace(os.Getenv("PGRST_JWT_AUD")); value != "" {
		return value
	}
	return envRequired("MGR_RPC_RW_BASE_URL")
}

func NewFromEnv(httpClient *http.Client) *Client {
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 60 * time.Second}
	}
	ConfigureHTTPClient(httpClient)
	return &Client{
		RO:   envRequired("MGR_RPC_RO_BASE_URL"),
		RW:   envRequired("MGR_RPC_RW_BASE_URL"),
		HTTP: httpClient,
	}
}

func ConfigureHTTPClient(httpClient *http.Client) *http.Client {
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 60 * time.Second}
	}
	var transport *http.Transport
	if httpClient.Transport == nil {
		transport = http.DefaultTransport.(*http.Transport).Clone()
	} else if existing, ok := httpClient.Transport.(*http.Transport); ok {
		transport = existing.Clone()
	} else {
		return httpClient
	}
	resolver := &net.Resolver{
		PreferGo: true,
		Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
			var lastErr error
			for _, server := range externalDNSServers() {
				d := net.Dialer{Timeout: durationEnv("MGR_RPC_DNS_TIMEOUT", 2*time.Second)}
				conn, err := d.DialContext(ctx, network, server)
				if err == nil {
					return conn, nil
				}
				lastErr = err
			}
			if lastErr != nil {
				return nil, lastErr
			}
			return nil, fmt.Errorf("no external DNS servers configured")
		},
	}
	transport.DialContext = (&net.Dialer{
		Timeout:   durationEnv("MGR_RPC_DIAL_TIMEOUT", 10*time.Second),
		KeepAlive: 30 * time.Second,
		Resolver:  resolver,
	}).DialContext
	httpClient.Transport = transport
	return httpClient
}

func externalDNSServers() []string {
	raw := strings.TrimSpace(os.Getenv("MGR_RPC_DNS_SERVERS"))
	if raw == "" {
		raw = strings.TrimSpace(os.Getenv("SAAS_DNS_SERVERS"))
	}
	if raw == "" {
		raw = "223.5.5.5:53,119.29.29.29:53,1.1.1.1:53"
	}
	out := []string{}
	for _, item := range strings.FieldsFunc(raw, func(r rune) bool { return r == ',' || r == ' ' || r == ';' }) {
		item = strings.TrimSpace(item)
		if item == "" {
			continue
		}
		if !strings.Contains(item, ":") {
			item += ":53"
		}
		out = append(out, item)
	}
	return out
}

func durationEnv(key string, fallback time.Duration) time.Duration {
	raw := strings.TrimSpace(os.Getenv(key))
	if raw == "" {
		return fallback
	}
	value, err := time.ParseDuration(raw)
	if err != nil || value <= 0 {
		return fallback
	}
	return value
}

func (c *Client) Call(fn string, payload map[string]any, auth string) (any, error) {
	return c.CallRoute(Classify(fn), fn, payload, auth)
}

func (c *Client) CallMap(fn string, payload map[string]any, auth string) (map[string]any, error) {
	raw, err := c.Call(fn, payload, auth)
	if err != nil {
		return nil, err
	}
	if raw == nil {
		return map[string]any{}, nil
	}
	if out, ok := raw.(map[string]any); ok {
		return out, nil
	}
	return map[string]any{"data": raw}, nil
}

func (c *Client) CallRoute(route Route, fn string, payload map[string]any, auth string) (any, error) {
	if strings.TrimSpace(fn) == "" {
		return nil, fmt.Errorf("missing rpc name")
	}
	base := c.RW
	if route == RouteRO {
		base = c.RO
	}
	endpoint := base + "/rpc/" + fn
	if route == RouteRO {
		out, err := c.callHTTP("GET", endpoint, payload, auth, route, base, fn)
		if err == nil || !isGETFallbackError(err) {
			return out, err
		}
	}
	return c.callHTTP("POST", endpoint, payload, auth, route, base, fn)
}

func (c *Client) callHTTP(method, endpoint string, payload map[string]any, auth string, route Route, base, fn string) (any, error) {
	raw, _ := json.Marshal(payload)
	body := io.Reader(nil)
	if method == "POST" {
		body = bytes.NewReader(raw)
	} else if query := rpcQuery(payload); query != "" {
		endpoint += "?" + query
	}
	req, err := http.NewRequest(method, endpoint, body)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/json")
	req.Header.Set("Accept-Profile", "api")
	if method == "POST" {
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Content-Profile", "api")
	}
	if auth = NormalizeAuth(auth); auth != "" {
		req.Header.Set("Authorization", auth)
	}
	start := time.Now()
	res, err := c.HTTP.Do(req)
	duration := time.Since(start)
	host := hostOf(base)
	if err != nil {
		c.log(fn, route, host, 0, duration, err.Error())
		return nil, err
	}
	defer res.Body.Close()
	rawResp, _ := io.ReadAll(res.Body)
	var out any
	_ = json.Unmarshal(rawResp, &out)
	if res.StatusCode >= 300 {
		err := fmt.Errorf("%s failed via %s %s: http %d: %s", fn, route, host, res.StatusCode, strings.TrimSpace(string(rawResp)))
		c.log(fn, route, host, res.StatusCode, duration, err.Error())
		return nil, err
	}
	c.log(fn, route, host, res.StatusCode, duration, "")
	return out, nil
}

func rpcQuery(payload map[string]any) string {
	q := url.Values{}
	for key, raw := range payload {
		if raw == nil {
			continue
		}
		switch v := raw.(type) {
		case string:
			q.Set(key, v)
		case fmt.Stringer:
			q.Set(key, v.String())
		default:
			encoded, err := json.Marshal(v)
			if err != nil {
				q.Set(key, fmt.Sprint(v))
			} else {
				q.Set(key, string(encoded))
			}
		}
	}
	return q.Encode()
}

func isGETFallbackError(err error) bool {
	if err == nil {
		return false
	}
	msg := err.Error()
	return strings.Contains(msg, "http 401:") ||
		strings.Contains(msg, "http 403:") ||
		strings.Contains(msg, "http 404:") ||
		strings.Contains(msg, "http 405:") ||
		strings.Contains(msg, "PGRST202") ||
		strings.Contains(msg, "42501")
}

func NormalizeAuth(auth string) string {
	auth = strings.TrimSpace(auth)
	if auth == "" {
		return ""
	}
	if strings.HasPrefix(strings.ToLower(auth), "bearer ") {
		return auth
	}
	return "Bearer " + auth
}

func hostOf(raw string) string {
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" {
		return raw
	}
	return u.Host
}

func (c *Client) log(fn string, route Route, upstream string, status int, duration time.Duration, err string) {
	fields := map[string]any{
		"event":           "mgr_rpc",
		"rpc":             fn,
		"mgr_route":       string(route),
		"upstream_host":   upstream,
		"status":          status,
		"duration_ms":     duration.Milliseconds(),
		"nuclio_function": os.Getenv("NUCLIO_FUNCTION_NAME"),
		"pod":             os.Getenv("HOSTNAME"),
	}
	if err != "" {
		fields["error"] = err
	}
	raw, _ := json.Marshal(fields)
	if c.Logger != nil {
		c.Logger.Print(string(raw))
		return
	}
	log.Print(string(raw))
}

var readRPC = map[string]struct{}{
	"agent_memory_get":                      {},
	"agent_sandbox_get":                     {},
	"agent_session_get":                     {},
	"agent_session_list":                    {},
	"agent_tool_call_list":                  {},
	"agent_tool_call_quota_check":           {},
	"billing_my":                            {},
	"billing_model_price":                   {},
	"homepage_reference_project":            {},
	"homepage_reference_project_config_get": {},
	"image_billing_orders":                  {},
	"image_product_bootstrap":               {},
	"image_registry_check":                  {},
	"image_support_tickets":                 {},
	"me":                                    {},
	"outline_by_id":                         {},
	"payment_order_get":                     {},
	"project_list":                          {},
	"project_single":                        {},
	"prompt_get_prompts":                    {},
	"script_list_with_elements_paged":       {},
	"service_bg_task_get":                   {},
	"service_bg_task_group_task_ids":        {},
	"service_bg_task_list_by_user":          {},
	"service_file_sync_get":                 {},
	"service_prompt_ai_config":              {},
	"service_reverse_image_prompt_price":    {},
	"setting_image_model_options":           {},
	"setting_text_models":                   {},
	"setting_video_model_list":              {},
	"storyboard_list":                       {},
	"user_invite_validate_code":             {},
}

var writeRPC = map[string]struct{}{
	"agent_memory_set":                         {},
	"agent_sandbox_ensure":                     {},
	"agent_sandbox_tools_set":                  {},
	"agent_session_create":                     {},
	"agent_tool_call_record":                   {},
	"assets_image_task_create":                 {},
	"assets_image_task_update":                 {},
	"assets_save":                              {},
	"auth_login_feishu":                        {},
	"auth_login_phone":                         {},
	"auth_phone_code_prepare":                  {},
	"auth_phone_code_revoke":                   {},
	"auth_register_phone":                      {},
	"billing_consume_for_quota":                {},
	"creator_profile_set_avatar":               {},
	"import_docx_save":                         {},
	"image_billing_order_create":               {},
	"image_support_ticket_create":              {},
	"prompt_update_prompt":                     {},
	"public_asset_add":                         {},
	"script_append_episode_assets":             {},
	"script_save_content":                      {},
	"script_save_post_content":                 {},
	"service_bg_task_claim_pending":            {},
	"service_bg_task_create":                   {},
	"service_bg_task_delete_terminal_by_scope": {},
	"service_bg_task_enqueue":                  {},
	"service_bg_task_fail":                     {},
	"service_bg_task_fail_structured":          {},
	"service_bg_task_finish":                   {},
	"service_bg_task_patch":                    {},
	"service_billing_credit_recharge":          {},
	"service_billing_record":                   {},
	"service_file_sync_apply_business_path":    {},
	"service_file_sync_scan_register":          {},
	"service_payment_order_create":             {},
	"service_payment_order_update_status":      {},
	"storyboard_keep":                          {},
	"storyboard_save":                          {},
	"user_daily_login_credit_tick":             {},
	"user_invite_bind":                         {},
	"video_create":                             {},
}

func Classify(fn string) Route {
	name := strings.TrimSpace(fn)
	if _, ok := writeRPC[name]; ok {
		return RouteRW
	}
	if _, ok := readRPC[name]; ok {
		return RouteRO
	}
	lower := strings.ToLower(name)
	if strings.HasPrefix(lower, "service_") {
		return RouteRW
	}
	mutatingWords := []string{"save", "update", "delete", "remove", "clear", "create", "generate", "consume", "recharge", "bind", "keep", "set", "sync", "patch", "prepare", "revoke", "register", "login"}
	for _, word := range mutatingWords {
		if strings.Contains(lower, word) {
			return RouteRW
		}
	}
	readSuffixes := []string{"_list", "_get", "_detail", "_options", "_summary", "_map", "_paged", "_price", "_config"}
	for _, suffix := range readSuffixes {
		if strings.HasSuffix(lower, suffix) {
			return RouteRO
		}
	}
	return RouteRW
}
