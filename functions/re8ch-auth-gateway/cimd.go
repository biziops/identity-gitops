package main

// CIMD translates reviewed URL client identifiers to dedicated GoTrue clients.
// GoTrue remains the only issuer and owns consent, codes, PKCE and refresh state.
import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

type cimdClient struct {
	ClientID     string   `json:"client_id"`
	UpstreamID   string   `json:"upstream_id"`
	Resource     string   `json:"resource"`
	RedirectURIs []string `json:"redirect_uris"`
}
type cimdMetadata struct {
	ClientID      string   `json:"client_id"`
	ClientName    string   `json:"client_name"`
	RedirectURIs  []string `json:"redirect_uris"`
	GrantTypes    []string `json:"grant_types"`
	ResponseTypes []string `json:"response_types"`
	AuthMethod    string   `json:"token_endpoint_auth_method"`
	Secret        *string  `json:"client_secret"`
}

var cimdUUID = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)

func cimdHTTPS(raw string) bool {
	u, err := url.Parse(raw)
	return err == nil && u.Scheme == "https" && u.Hostname() != "" && u.User == nil && u.Fragment == "" && u.RawQuery == "" && !u.ForceQuery && (u.Port() == "" || u.Port() == "443")
}
func cimdConfig() ([]cimdClient, string, error) {
	var clients []cimdClient
	base := strings.TrimSuffix(env("AUTH_CIMD_PUBLIC_URL", ""), "/")
	if !cimdHTTPS(base) || json.Unmarshal([]byte(env("AUTH_CIMD_CLIENTS", "")), &clients) != nil || len(clients) == 0 {
		return nil, "", errors.New("CIMD is not configured")
	}
	ids, upstream := map[string]bool{}, map[string]bool{}
	for _, c := range clients {
		u, _ := url.Parse(c.ClientID)
		if !cimdHTTPS(c.ClientID) || u.Path == "" || !cimdUUID.MatchString(c.UpstreamID) || !cimdHTTPS(c.Resource) || len(c.RedirectURIs) == 0 || ids[c.ClientID] || upstream[c.UpstreamID] {
			return nil, "", errors.New("invalid CIMD configuration")
		}
		for _, redirect := range c.RedirectURIs {
			if !cimdHTTPS(redirect) {
				return nil, "", errors.New("only exact HTTPS callbacks are supported")
			}
		}
		ids[c.ClientID], upstream[c.UpstreamID] = true, true
	}
	return clients, base, nil
}

// Resolve once, reject non-public answers, then dial the validated IP. No proxy,
// redirects, or second DNS lookup may bypass the metadata fetch boundary.
func cimdPublicIP(ip netip.Addr) bool {
	ip = ip.Unmap()
	if !ip.IsGlobalUnicast() || ip.IsPrivate() || ip.IsLoopback() || ip.IsLinkLocalUnicast() {
		return false
	}
	for _, raw := range []string{"0.0.0.0/8", "100.64.0.0/10", "192.0.0.0/24", "192.0.2.0/24", "198.18.0.0/15", "198.51.100.0/24", "203.0.113.0/24", "240.0.0.0/4", "2001:db8::/32", "2001::/23", "2002::/16", "64:ff9b::/96", "64:ff9b:1::/48"} {
		if netip.MustParsePrefix(raw).Contains(ip) {
			return false
		}
	}
	return ip.Is4() || netip.MustParsePrefix("2000::/3").Contains(ip)
}

var cimdMetadataHTTP = &http.Client{
	Timeout:       5 * time.Second,
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	Transport: &http.Transport{MaxIdleConns: 16, MaxIdleConnsPerHost: 2, IdleConnTimeout: 30 * time.Second,
		DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
			host, port, err := net.SplitHostPort(address)
			if err != nil || port != "443" {
				return nil, errors.New("invalid metadata address")
			}
			ips, err := net.DefaultResolver.LookupNetIP(ctx, "ip", host)
			if err != nil || len(ips) == 0 {
				return nil, errors.New("metadata DNS unavailable")
			}
			for _, ip := range ips {
				if !cimdPublicIP(ip) {
					return nil, errors.New("non-public metadata address")
				}
			}
			return (&net.Dialer{Timeout: 3 * time.Second}).DialContext(ctx, network, net.JoinHostPort(ips[0].String(), port))
		},
	},
}

func cimdFetch(c cimdClient) (cimdMetadata, error) {
	var m cimdMetadata
	req, _ := http.NewRequest(http.MethodGet, c.ClientID, nil)
	req.Header.Set("Accept", "application/json")
	resp, err := cimdMetadataHTTP.Do(req)
	if err != nil {
		return m, errors.New("client metadata unavailable")
	}
	defer resp.Body.Close()
	typ, _, _ := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	body, err := io.ReadAll(io.LimitReader(resp.Body, 65537))
	if err != nil || len(body) > 65536 || resp.StatusCode != 200 || typ != "application/json" || json.Unmarshal(body, &m) != nil {
		return m, errors.New("invalid client metadata response")
	}
	if m.ClientID != c.ClientID || strings.TrimSpace(m.ClientName) == "" || len(m.RedirectURIs) == 0 || m.Secret != nil || m.AuthMethod != "none" ||
		(len(m.GrantTypes) > 0 && !slices.Contains(m.GrantTypes, "authorization_code")) || (len(m.ResponseTypes) > 0 && !slices.Contains(m.ResponseTypes, "code")) {
		return m, errors.New("invalid client metadata")
	}
	return m, nil
}
func cimdError(status int, code string) nuclio.Response {
	return cimdJSON(status, map[string]any{"error": code})
}
func cimdJSON(status int, v any) nuclio.Response {
	body, _ := json.Marshal(v)
	return nuclio.Response{StatusCode: status, ContentType: "application/json", Body: body, Headers: map[string]any{"Cache-Control": "no-store", "Pragma": "no-cache"}}
}
func cimdRoute(event nuclio.Event, path string) nuclio.Response {
	clients, base, err := cimdConfig()
	if err != nil {
		return cimdError(503, "temporarily_unavailable")
	}
	switch {
	case event.GetMethod() == "GET" && path == "/v2/cimd/.well-known/oauth-authorization-server":
		// Publish this response at the GoTrue issuer's RFC 8414 discovery route.
		// It is OAuth-only: GoTrue ID tokens have UUID audiences, not URL audiences.
		return cimdJSON(200, map[string]any{
			"issuer": identityAuthURL, "authorization_endpoint": base + "/authorize", "token_endpoint": base + "/token",
			"jwks_uri": identityAuthURL + "/.well-known/jwks.json", "response_types_supported": []string{"code"},
			"grant_types_supported":                 []string{"authorization_code", "refresh_token"},
			"token_endpoint_auth_methods_supported": []string{"none"}, "code_challenge_methods_supported": []string{"S256"},
			"scopes_supported": []string{"email", "profile", "phone", "offline_access"}, "client_id_metadata_document_supported": true,
		})
	case event.GetMethod() == "GET" && path == "/v2/cimd/authorize":
		params, err := url.ParseQuery(requestURL(event).RawQuery)
		if err != nil {
			return cimdError(400, "invalid_request")
		}
		return cimdAuthorize(clients, params)
	case event.GetMethod() == "POST" && path == "/v2/cimd/token":
		typ, _, _ := mime.ParseMediaType(event.GetHeaderString("Content-Type"))
		if typ != "application/x-www-form-urlencoded" || len(event.GetBody()) > 16384 || event.GetHeaderString("Authorization") != "" || requestURL(event).RawQuery != "" {
			return cimdError(400, "invalid_request")
		}
		params, err := url.ParseQuery(string(event.GetBody()))
		if err != nil {
			return cimdError(400, "invalid_request")
		}
		return cimdToken(clients, params)
	default:
		return cimdError(404, "invalid_request")
	}
}
func cimdResolve(clients []cimdClient, p url.Values, authorize bool) (cimdClient, string) {
	var client cimdClient
	for _, values := range p {
		if len(values) != 1 {
			return client, "invalid_request"
		}
	}
	for _, c := range clients {
		if c.ClientID == p.Get("client_id") {
			client = c
			break
		}
	}
	if client.ClientID == "" || p.Has("client_secret") {
		return client, "invalid_client"
	}
	if p.Get("resource") != client.Resource {
		return client, "invalid_target"
	}
	for _, scope := range strings.Fields(p.Get("scope")) {
		if !slices.Contains([]string{"email", "profile", "phone", "offline_access"}, scope) {
			return client, "invalid_scope"
		}
	}
	m, err := cimdFetch(client)
	if err != nil {
		return client, "invalid_client"
	}
	if authorize || p.Get("grant_type") == "authorization_code" {
		if !slices.Contains(client.RedirectURIs, p.Get("redirect_uri")) || !slices.Contains(m.RedirectURIs, p.Get("redirect_uri")) {
			return client, "invalid_request"
		}
	} else if !slices.Contains(m.GrantTypes, "refresh_token") {
		return client, "unauthorized_client"
	}
	return client, ""
}
func cimdAuthorize(clients []cimdClient, p url.Values) nuclio.Response {
	for k := range p {
		if !slices.Contains([]string{"client_id", "redirect_uri", "response_type", "scope", "state", "code_challenge", "code_challenge_method", "resource"}, k) {
			return cimdError(400, "invalid_request")
		}
	}
	if p.Get("response_type") != "code" || p.Get("code_challenge_method") != "S256" || p.Get("state") == "" {
		return cimdError(400, "invalid_request")
	}
	challenge, err := base64.RawURLEncoding.DecodeString(p.Get("code_challenge"))
	if err != nil || len(challenge) != 32 {
		return cimdError(400, "invalid_request")
	}
	c, code := cimdResolve(clients, p, true)
	if code != "" {
		return cimdError(400, code)
	}
	p.Set("client_id", c.UpstreamID)
	// Fixed resource per dedicated UUID; the access-token hook binds its audience.
	// v2.196.0's form token handler does not parse resource, so never send it on
	// just one leg of GoTrue's code flow. Both legs use the same fixed mapping.
	p.Del("resource")
	return nuclio.Response{StatusCode: 302, Headers: map[string]any{"Location": identityAuthURL + "/oauth/authorize?" + p.Encode(), "Cache-Control": "no-store", "Referrer-Policy": "no-referrer"}}
}
func cimdToken(clients []cimdClient, p url.Values) nuclio.Response {
	for k := range p {
		if !slices.Contains([]string{"client_id", "redirect_uri", "grant_type", "code", "code_verifier", "refresh_token", "resource", "scope"}, k) {
			return cimdError(400, "invalid_request")
		}
	}
	if !slices.Contains([]string{"authorization_code", "refresh_token"}, p.Get("grant_type")) {
		return cimdError(400, "unsupported_grant_type")
	}
	c, code := cimdResolve(clients, p, false)
	if code != "" {
		return cimdError(400, code)
	}
	p.Set("client_id", c.UpstreamID)
	p.Del("resource")
	req, err := http.NewRequest(http.MethodPost, identityAuthBackendURL()+"/oauth/token", strings.NewReader(p.Encode()))
	if err != nil {
		return cimdError(502, "server_error")
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	client := *httpClient
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	resp, err := client.Do(req)
	if err != nil {
		return cimdError(502, "server_error")
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, (1<<20)+1))
	if err != nil || len(body) > 1<<20 {
		return cimdError(502, "server_error")
	}
	var out map[string]any
	if json.Unmarshal(body, &out) != nil {
		return cimdError(502, "server_error")
	}
	if resp.StatusCode != 200 {
		// Never return upstream diagnostics or redirects containing code/token data.
		if slices.Contains([]string{"invalid_grant", "invalid_client", "invalid_request", "unauthorized_client", "unsupported_grant_type", "invalid_scope"}, asString(out["error"])) && resp.StatusCode == 400 {
			return cimdError(400, asString(out["error"]))
		}
		return cimdError(502, "server_error")
	}
	// This response comes directly from the configured trusted GoTrue endpoint.
	// Resource servers still MUST verify its signature, expiry, issuer and audience.
	if !cimdTokenBound(asString(out["access_token"]), c) || out["id_token"] != nil {
		return cimdError(502, "server_error")
	}
	return cimdJSON(200, out)
}
func cimdTokenBound(token string, c cimdClient) bool {
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return false
	}
	raw, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return false
	}
	var claims struct {
		Issuer   string `json:"iss"`
		Audience any    `json:"aud"`
		ClientID string `json:"client_id"`
		Subject  string `json:"sub"`
	}
	if json.Unmarshal(raw, &claims) != nil {
		return false
	}
	return claims.Issuer == identityAuthURL && claims.Audience == c.Resource && claims.ClientID == c.UpstreamID && claims.Subject != ""
}
