package main

import (
	"net/http"
	"testing"
)

func TestLegacyRPCInitializationPreservesIdentityTransport(t *testing.T) {
	oldClient, oldBackend := httpClient, rpcBackend
	defer func() { httpClient, rpcBackend = oldClient, oldBackend }()
	for _, transport := range []http.RoundTripper{nil, http.DefaultTransport.(*http.Transport).Clone()} {
		httpClient = &http.Client{Transport: transport}
		rpcBackend = nil
		t.Setenv("MGR_RPC_RO_BASE_URL", "http://127.0.0.1:3000")
		t.Setenv("MGR_RPC_RW_BASE_URL", "http://127.0.0.1:3000")
		backend := rpc().(mgrAuthRPC)
		if httpClient.Transport != transport {
			t.Fatal("legacy RPC changed shared identity DNS transport")
		}
		if backend.client.HTTP == httpClient {
			t.Fatal("legacy RPC still shares mutable HTTP client")
		}
		if backend.client.HTTP.Transport == transport {
			t.Fatal("RPC-specific transport missing")
		}
	}
}
