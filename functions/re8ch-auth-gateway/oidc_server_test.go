package main

import (
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"testing"
	"time"
)

func TestOIDCTokenErrorsUseOAuthResponseShape(t *testing.T) {
	privateKey, err := rsa.GenerateKey(rand.Reader, 1024)
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("AUTH_OIDC_SIGNING_KEY_PEM", string(pem.EncodeToMemory(&pem.Block{Type: "RSA PRIVATE KEY", Bytes: x509.MarshalPKCS1PrivateKey(privateKey)})))
	response := oidcToken(&testEvent{body: []byte("%invalid")})
	if response.StatusCode != 400 {
		t.Fatalf("status = %d, want 400", response.StatusCode)
	}
	var body map[string]any
	if err := json.Unmarshal(response.Body, &body); err != nil {
		t.Fatal(err)
	}
	if body["error"] != "invalid_request" || body["error_description"] != "Invalid token request" {
		t.Fatalf("nonstandard OAuth token error: %#v", body)
	}
}

func TestUpstreamOIDCTokenSignatureAndExpiry(t *testing.T) {
	privateKey, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("AUTH_OIDC_SIGNING_KEY_PEM", string(pem.EncodeToMemory(&pem.Block{Type: "RSA PRIVATE KEY", Bytes: x509.MarshalPKCS1PrivateKey(privateKey)})))
	t.Setenv("AUTH_OIDC_ISSUER", "https://auth.re8ch.com")
	t.Setenv("AUTH_OIDC_CLIENT_ID", "stalwart-idp")
	key, err := oidcSigningKey()
	if err != nil {
		t.Fatal(err)
	}
	claims := map[string]any{"iss": upstreamIssuer(), "sub": "re8ch:user:42", "aud": "stalwart-idp", "exp": time.Now().Add(time.Minute).Unix(), "token_use": "access"}
	signed, err := jwtSign(key, claims)
	if err != nil {
		t.Fatal(err)
	}
	verified, err := jwtVerify(key, signed)
	if err != nil || verified["sub"] != "re8ch:user:42" {
		t.Fatalf("verify: %#v, %v", verified, err)
	}
	claims["exp"] = time.Now().Add(-time.Minute).Unix()
	expired, err := jwtSign(key, claims)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = jwtVerify(key, expired); err == nil {
		t.Fatal("expired token accepted")
	}
}

func TestPublicPKCEClientsAcceptOnlyLoopbackCallbacks(t *testing.T) {
	t.Setenv("AUTH_OIDC_CLIENT_ID", "stalwart-idp")
	t.Setenv("AUTH_OIDC_REDIRECT_URI", "https://id-stalwart.tools.re8ch.com/account/oauth/callback")
	t.Setenv("AUTH_OIDC_PUBLIC_CLIENT_IDS", "re8ch-cloud-platform-tool,re8ch-platform-admin,re8ch-tenant")

	if secret, ok := oidcClient("re8ch-cloud-platform-tool", "http://127.0.0.1:58812/callback/9JA4-dwK5H4K"); !ok || secret != "" {
		t.Fatal("valid public PKCE client callback rejected")
	}
	for _, redirect := range []string{
		"https://127.0.0.1:58812/callback/x",
		"http://127.0.0.1/callback/x",
		"http://127.0.0.1:58812/not-callback/x",
		"http://evil.example:58812/callback/x",
	} {
		if _, ok := oidcClient("re8ch-cloud-platform-tool", redirect); ok {
			t.Fatalf("unsafe redirect accepted: %s", redirect)
		}
	}
	if _, ok := oidcClient("unknown-client", "http://127.0.0.1:58812/callback/x"); ok {
		t.Fatal("unknown public client accepted")
	}
}

func TestCloudDiskWebClientRequiresExactCallbackAndSecret(t *testing.T) {
	t.Setenv("AUTH_OIDC_CLOUD_DISK_CLIENT_SECRET", "test-secret")
	if secret, ok := oidcClient(cloudDiskClientID, cloudDiskRedirectURI); !ok || secret != "test-secret" {
		t.Fatal("cloud disk OIDC client rejected")
	}
	for _, redirect := range []string{
		"http://cloud-disk.service.re8ch.com/oauth2/callback",
		"https://cloud-disk.service.re8ch.com/oauth2/callback?next=evil",
		"https://evil.example/oauth2/callback",
	} {
		if _, ok := oidcClient(cloudDiskClientID, redirect); ok {
			t.Fatalf("unsafe callback accepted: %s", redirect)
		}
	}
	if secret, ok := oidcTokenClient(cloudDiskClientID, "", "refresh_token"); !ok || secret != "test-secret" {
		t.Fatal("cloud disk refresh client rejected")
	}
	if !allowedOIDCAudience(cloudDiskClientID) {
		t.Fatal("cloud disk audience rejected")
	}
	t.Setenv("AUTH_OIDC_CLOUD_DISK_CLIENT_SECRET", "")
	if _, ok := oidcClient(cloudDiskClientID, cloudDiskRedirectURI); ok || allowedOIDCAudience(cloudDiskClientID) {
		t.Fatal("unconfigured cloud disk client accepted")
	}
}

func TestLiteLLMClientRequiresExactCallbackAndSecret(t *testing.T) {
	t.Setenv("AUTH_OIDC_LITELLM_CLIENT_SECRET", "test-secret")
	if secret, ok := oidcClient(litellmClientID, litellmRedirectURI); !ok || secret != "test-secret" {
		t.Fatal("LiteLLM OIDC client rejected")
	}
	for _, redirect := range []string{
		"http://litellm.service.re8ch.com/sso/callback",
		"https://litellm.service.re8ch.com/sso/callback?next=evil",
		"https://evil.example/sso/callback",
	} {
		if _, ok := oidcClient(litellmClientID, redirect); ok {
			t.Fatalf("unsafe callback accepted: %s", redirect)
		}
	}
	if secret, ok := oidcTokenClient(litellmClientID, "", "refresh_token"); !ok || secret != "test-secret" {
		t.Fatal("LiteLLM refresh client rejected")
	}
	if !allowedOIDCAudience(litellmClientID) {
		t.Fatal("LiteLLM audience rejected")
	}
	t.Setenv("AUTH_OIDC_LITELLM_CLIENT_SECRET", "")
	if _, ok := oidcClient(litellmClientID, litellmRedirectURI); ok || allowedOIDCAudience(litellmClientID) {
		t.Fatal("unconfigured LiteLLM client accepted")
	}
}

func TestCubeSandboxClientRequiresExactCallbackAndSecret(t *testing.T) {
	t.Setenv("AUTH_OIDC_CUBE_SANDBOX_CLIENT_SECRET", "test-secret")
	if secret, ok := oidcClient(cubeSandboxClientID, cubeSandboxRedirectURI); !ok || secret != "test-secret" {
		t.Fatal("CubeSandbox OIDC client rejected")
	}
	for _, redirect := range []string{
		"http://cube.service.re8ch.com/oauth2/callback",
		"https://cube.service.re8ch.com/oauth2/callback?next=evil",
		"https://evil.example/oauth2/callback",
	} {
		if _, ok := oidcClient(cubeSandboxClientID, redirect); ok {
			t.Fatalf("unsafe callback accepted: %s", redirect)
		}
	}
	if secret, ok := oidcTokenClient(cubeSandboxClientID, "", "refresh_token"); !ok || secret != "test-secret" {
		t.Fatal("CubeSandbox refresh client rejected")
	}
	if !allowedOIDCAudience(cubeSandboxClientID) {
		t.Fatal("CubeSandbox audience rejected")
	}
	t.Setenv("AUTH_OIDC_CUBE_SANDBOX_CLIENT_SECRET", "")
	if _, ok := oidcClient(cubeSandboxClientID, cubeSandboxRedirectURI); ok || allowedOIDCAudience(cubeSandboxClientID) {
		t.Fatal("unconfigured CubeSandbox client accepted")
	}
}

func TestStalwartWebUIAcceptsOnlyRegisteredCallbacks(t *testing.T) {
	t.Setenv("AUTH_OIDC_CLIENT_ID", "stalwart-idp")
	t.Setenv("AUTH_OIDC_STALWART_WEBUI_REDIRECT_URIS",
		"https://id.re8ch.com/account/oauth/callback,https://stalwart-admin.service.re8ch.com/admin/oauth/callback,https://mail.re8ch.com/en/auth/callback,https://mail.re8ch.com/zh-TW/auth/callback,https://tools.service.re8ch.com/collaboration/oauth/callback")
	for _, redirect := range []string{
		"https://id.re8ch.com/account/oauth/callback",
		"https://stalwart-admin.service.re8ch.com/admin/oauth/callback",
		"https://mail.re8ch.com/en/auth/callback",
		"https://mail.re8ch.com/zh-TW/auth/callback",
		"https://tools.service.re8ch.com/collaboration/oauth/callback",
	} {
		if secret, ok := oidcClient("stalwart-webui", redirect); !ok || secret != "" {
			t.Fatalf("registered Stalwart callback rejected: %s", redirect)
		}
	}
	for _, redirect := range []string{
		"https://evil.example/account/oauth/callback",
		"http://id.re8ch.com/account/oauth/callback",
		"https://id.re8ch.com/account/oauth/callback?next=evil",
		"https://id.re8ch.com/other",
		"https://mail.re8ch.com/fr/auth/callback",
		"https://mail.re8ch.com/en/auth/callback?next=evil",
		"http://mail.re8ch.com/en/auth/callback",
		"https://tools.service.re8ch.com/collaboration/oauth/other",
		"https://evil.example/collaboration/oauth/callback",
	} {
		if _, ok := oidcClient("stalwart-webui", redirect); ok {
			t.Fatalf("unregistered callback accepted: %s", redirect)
		}
	}
	if _, ok := oidcTokenClient("stalwart-webui", "", "refresh_token"); !ok {
		t.Fatal("registered Stalwart refresh client rejected")
	}
	if !allowedOIDCAudience("stalwart-webui") {
		t.Fatal("registered Stalwart audience rejected")
	}
	t.Setenv("AUTH_OIDC_STALWART_WEBUI_REDIRECT_URIS", "")
	if _, ok := oidcClient("stalwart-webui", "https://id.re8ch.com/account/oauth/callback"); ok {
		t.Fatal("Stalwart client accepted without registration")
	}
	if allowedOIDCAudience("stalwart-webui") {
		t.Fatal("Stalwart audience accepted without registration")
	}
}
