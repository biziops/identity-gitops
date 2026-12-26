package main

import (
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"strings"
	"testing"
)

const testCIMDID = "https://claude.example/oauth/client-metadata"
const testCIMDUUID = "dd6ca58a-c418-4075-989d-940c1840a598"
const testCIMDCallback = "https://claude.example/api/mcp/auth_callback"
const testCIMDResource = "https://tools.example/mcp"

var testCIMDClient = cimdClient{ClientID: testCIMDID, UpstreamID: testCIMDUUID, Resource: testCIMDResource, RedirectURIs: []string{testCIMDCallback}}

type cimdTransport func(*http.Request) (*http.Response, error)

func (f cimdTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func setupCIMD(t *testing.T) {
	t.Helper()
	b, _ := json.Marshal([]cimdClient{testCIMDClient})
	t.Setenv("AUTH_CIMD_CLIENTS", string(b))
	t.Setenv("AUTH_CIMD_PUBLIC_URL", "https://api.example/auth/v2/cimd")
	old := cimdMetadataHTTP
	cimdMetadataHTTP = &http.Client{Transport: cimdTransport(func(r *http.Request) (*http.Response, error) {
		if r.URL.String() != testCIMDID || r.Header.Get("Authorization") != "" || r.Header.Get("Cookie") != "" {
			t.Fatalf("unexpected metadata request")
		}
		b, _ := json.Marshal(cimdMetadata{ClientID: testCIMDID, ClientName: "Claude", RedirectURIs: []string{testCIMDCallback}, AuthMethod: "none", GrantTypes: []string{"authorization_code", "refresh_token"}})
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": []string{"application/json"}}, Body: io.NopCloser(strings.NewReader(string(b)))}, nil
	})}
	t.Cleanup(func() { cimdMetadataHTTP = old })
}
func cimdAuthParams() url.Values {
	return url.Values{
		"client_id": {testCIMDID}, "redirect_uri": {testCIMDCallback}, "resource": {testCIMDResource}, "response_type": {"code"}, "state": {"opaque-state"}, "scope": {"email offline_access"}, "code_challenge_method": {"S256"}, "code_challenge": {base64.RawURLEncoding.EncodeToString(make([]byte, 32))},
	}
}
func TestCIMDAuthorizeKeepsGoTrueConsentAndPKCE(t *testing.T) {
	setupCIMD(t)
	p := cimdAuthParams()
	r := route(&testEvent{method: "GET", path: "/auth/v2/cimd/authorize", url: "https://api.example/auth/v2/cimd/authorize?" + p.Encode()})
	if r.StatusCode != 302 {
		t.Fatalf("response: %d %s", r.StatusCode, r.Body)
	}
	u, _ := url.Parse(r.Headers["Location"].(string))
	q := u.Query()
	if !strings.HasPrefix(u.String(), identityAuthURL+"/oauth/authorize?") || q.Get("client_id") != testCIMDUUID || q.Has("resource") {
		t.Fatal("incorrect upstream mapping")
	}
	for _, key := range []string{"state", "redirect_uri", "scope", "code_challenge", "code_challenge_method"} {
		if q.Get(key) != p.Get(key) {
			t.Fatalf("changed %s", key)
		}
	}
}
func TestCIMDAuthorizationRejectsInvalidInputs(t *testing.T) {
	setupCIMD(t)
	for _, tc := range []struct{ key, value string }{
		{"client_id", "https://127.0.0.1/metadata"}, {"client_id", testCIMDUUID}, {"resource", "https://other.example/mcp"},
		{"redirect_uri", "https://evil.example/callback"}, {"code_challenge_method", "plain"}, {"code_challenge", "short"}, {"scope", "openid"}, {"scope", "groups"}, {"request_uri", "https://evil.example/request"}, {"state", ""},
	} {
		t.Run(tc.key+tc.value, func(t *testing.T) {
			p := cimdAuthParams()
			p.Set(tc.key, tc.value)
			r := cimdAuthorize([]cimdClient{testCIMDClient}, p)
			if r.StatusCode != 400 || r.Headers["Location"] != nil {
				t.Fatalf("accepted: %d", r.StatusCode)
			}
		})
	}
	p := cimdAuthParams()
	p.Add("redirect_uri", testCIMDCallback)
	if cimdAuthorize([]cimdClient{testCIMDClient}, p).StatusCode != 400 {
		t.Fatal("duplicate accepted")
	}
}
func TestCIMDMetadataValidation(t *testing.T) {
	setupCIMD(t)
	for _, tc := range []struct {
		name, body string
		status     int
	}{
		{"wrong identity", `{"client_id":"https://other.example/meta","client_name":"Claude","redirect_uris":["` + testCIMDCallback + `"],"token_endpoint_auth_method":"none"}`, 200},
		{"secret method", `{"client_id":"` + testCIMDID + `","client_name":"Claude","redirect_uris":["` + testCIMDCallback + `"],"token_endpoint_auth_method":"client_secret_post"}`, 200},
		{"secret", `{"client_id":"` + testCIMDID + `","client_name":"Claude","redirect_uris":["` + testCIMDCallback + `"],"token_endpoint_auth_method":"none","client_secret":"bad"}`, 200},
		{"redirect", "{}", 302}, {"unavailable", "{}", 403}, {"too large", strings.Repeat(" ", 65537), 200}, {"trailing json", "{} {}", 200},
	} {
		t.Run(tc.name, func(t *testing.T) {
			cimdMetadataHTTP.Transport = cimdTransport(func(*http.Request) (*http.Response, error) {
				return &http.Response{StatusCode: tc.status, Header: http.Header{"Content-Type": []string{"application/json"}}, Body: io.NopCloser(strings.NewReader(tc.body))}, nil
			})
			if _, err := cimdFetch(testCIMDClient); err == nil {
				t.Fatal("accepted bad metadata")
			}
		})
	}
}
func cimdTestJWT(audience, clientID string) string {
	b, _ := json.Marshal(map[string]string{"iss": identityAuthURL, "aud": audience, "sub": "user-uuid", "client_id": clientID})
	return "header." + base64.RawURLEncoding.EncodeToString(b) + ".signature"
}
func TestCIMDTokenCodeAndRefreshPreserveGoTrueBinding(t *testing.T) {
	setupCIMD(t)
	for _, grant := range []string{"authorization_code", "refresh_token"} {
		t.Run(grant, func(t *testing.T) {
			upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.URL.Path != "/oauth/token" || r.Method != "POST" || r.Header.Get("Authorization") != "" {
					t.Error("wrong upstream request")
				}
				r.ParseForm()
				if r.Form.Get("client_id") != testCIMDUUID || r.Form.Get("grant_type") != grant || r.Form.Has("resource") {
					t.Error("wrong token mapping")
				}
				if grant == "authorization_code" && (r.Form.Get("code") != "one-use-code" || r.Form.Get("code_verifier") != "verifier" || r.Form.Get("redirect_uri") != testCIMDCallback) {
					t.Error("code fields lost")
				}
				if grant == "refresh_token" && r.Form.Get("refresh_token") != "old-refresh" {
					t.Error("refresh lost")
				}
				json.NewEncoder(w).Encode(map[string]any{"access_token": cimdTestJWT(testCIMDResource, testCIMDUUID), "refresh_token": "rotated-refresh", "token_type": "bearer"})
			}))
			defer upstream.Close()
			old := identityAuthURL
			identityAuthURL = upstream.URL
			defer func() { identityAuthURL = old }()
			p := url.Values{"client_id": {testCIMDID}, "resource": {testCIMDResource}, "grant_type": {grant}, "redirect_uri": {testCIMDCallback}, "code": {"one-use-code"}, "code_verifier": {"verifier"}, "refresh_token": {"old-refresh"}}
			r := route(&testEvent{method: "POST", path: "/auth/v2/cimd/token", body: []byte(p.Encode()), headers: map[string]string{"Content-Type": "application/x-www-form-urlencoded"}})
			if r.StatusCode != 200 || bodyMap(t, r)["refresh_token"] != "rotated-refresh" || r.Headers["Cache-Control"] != "no-store" {
				t.Fatalf("bad response %d %s", r.StatusCode, r.Body)
			}
		})
	}
}
func TestCIMDTokenRejectsUnboundTokensAndRedirects(t *testing.T) {
	setupCIMD(t)
	for _, tc := range []struct {
		name, aud, id string
		status        int
	}{
		{"ordinary login", "authenticated", testCIMDUUID, 200}, {"other resource", "https://other.example/mcp", testCIMDUUID, 200}, {"other client", testCIMDResource, "different-client", 200}, {"redirect", testCIMDResource, testCIMDUUID, 302},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Location", "https://evil.example/")
				w.WriteHeader(tc.status)
				json.NewEncoder(w).Encode(map[string]any{"access_token": cimdTestJWT(tc.aud, tc.id), "refresh_token": "never-return"})
			}))
			defer s.Close()
			old := identityAuthURL
			identityAuthURL = s.URL
			defer func() { identityAuthURL = old }()
			p := url.Values{"client_id": {testCIMDID}, "resource": {testCIMDResource}, "grant_type": {"refresh_token"}, "refresh_token": {"old"}}
			r := cimdToken([]cimdClient{testCIMDClient}, p)
			if r.StatusCode != 502 || strings.Contains(string(r.Body), "never-return") || r.Headers["Location"] != nil {
				t.Fatal("upstream response leaked")
			}
		})
	}
}
func TestCIMDPublicAddressBoundary(t *testing.T) {
	for _, ip := range []string{"127.0.0.1", "10.0.0.1", "169.254.169.254", "100.64.0.1", "192.168.1.1", "198.18.0.1", "0.0.0.0", "::1", "::ffff:127.0.0.1", "fc00::1", "fe80::1", "2001:db8::1", "64:ff9b::a00:1", "2002:7f00:1::"} {
		if cimdPublicIP(netip.MustParseAddr(ip)) {
			t.Fatalf("allowed %s", ip)
		}
	}
	for _, ip := range []string{"1.1.1.1", "2606:4700:4700::1111"} {
		if !cimdPublicIP(netip.MustParseAddr(ip)) {
			t.Fatalf("rejected %s", ip)
		}
	}
}
func TestCIMDDiscoveryAndDisabledConfiguration(t *testing.T) {
	setupCIMD(t)
	e := &testEvent{method: "GET", path: "/auth/v2/cimd/.well-known/oauth-authorization-server"}
	r := route(e)
	m := bodyMap(t, r)
	if r.StatusCode != 200 || m["issuer"] != identityAuthURL || m["client_id_metadata_document_supported"] != true || m["token_endpoint"] != "https://api.example/auth/v2/cimd/token" {
		t.Fatal("bad discovery")
	}
	t.Setenv("AUTH_CIMD_CLIENTS", "")
	if route(e).StatusCode != 503 {
		t.Fatal("unconfigured CIMD advertised")
	}
}

func TestCIMDTransportBlocksPrivateAddressesAndRedirects(t *testing.T) {
	production := cimdMetadataHTTP
	for _, endpoint := range []string{"https://127.0.0.1/metadata", "https://[::1]/metadata", "https://169.254.169.254/metadata"} {
		if _, err := production.Get(endpoint); err == nil {
			t.Fatalf("private fetch allowed: %s", endpoint)
		}
	}
	copyClient := *production
	calls := 0
	copyClient.Transport = cimdTransport(func(*http.Request) (*http.Response, error) {
		calls++
		return &http.Response{StatusCode: 302, Header: http.Header{"Location": []string{"https://127.0.0.1/metadata"}}, Body: io.NopCloser(strings.NewReader(""))}, nil
	})
	response, err := copyClient.Get(testCIMDID)
	if err != nil {
		t.Fatal(err)
	}
	response.Body.Close()
	if calls != 1 || response.StatusCode != 302 {
		t.Fatal("followed metadata redirect")
	}
}

func TestCIMDCallbackMustRemainInPublishedMetadata(t *testing.T) {
	setupCIMD(t)
	cimdMetadataHTTP.Transport = cimdTransport(func(*http.Request) (*http.Response, error) {
		body := `{"client_id":"` + testCIMDID + `","client_name":"Claude","redirect_uris":["https://claude.example/new-callback"],"token_endpoint_auth_method":"none"}`
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": []string{"application/json"}}, Body: io.NopCloser(strings.NewReader(body))}, nil
	})
	if r := cimdAuthorize([]cimdClient{testCIMDClient}, cimdAuthParams()); r.StatusCode != 400 {
		t.Fatal("accepted removed callback")
	}
}

func TestCIMDConfigurationRejectsAmbiguousMappings(t *testing.T) {
	setupCIMD(t)
	cases := [][]cimdClient{{testCIMDClient, testCIMDClient}}
	other := testCIMDClient
	other.ClientID = "https://other.example/metadata"
	cases = append(cases, []cimdClient{testCIMDClient, other})
	other = testCIMDClient
	other.RedirectURIs = []string{"http://localhost/callback"}
	cases = append(cases, []cimdClient{other})
	for _, clients := range cases {
		b, _ := json.Marshal(clients)
		t.Setenv("AUTH_CIMD_CLIENTS", string(b))
		if _, _, err := cimdConfig(); err == nil {
			t.Fatal("ambiguous configuration accepted")
		}
	}
}
