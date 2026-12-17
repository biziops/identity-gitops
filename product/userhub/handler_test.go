package userhub

import (
	"bytes"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestPublishedDocument(t *testing.T) {
	mux := http.NewServeMux()
	Register(mux)
	server := httptest.NewServer(mux)
	defer server.Close()
	for _, path := range []string{"/auth/userhub", "/auth/userhub/", "/auth/v2/users", "/"} {
		resp, err := http.Get(server.URL + path)
		if err != nil {
			t.Fatal(err)
		}
		data, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		if err != nil {
			t.Fatal(err)
		}
		if path != "/auth/userhub" {
			if resp.StatusCode != 404 {
				t.Fatalf("unexpected route %s", path)
			}
			continue
		}
		if resp.StatusCode != 200 || !bytes.Equal(data, document) || !strings.Contains(resp.Header.Get("Content-Security-Policy"), "script-src 'sha256-") || !strings.Contains(resp.Header.Get("Cache-Control"), "no-store") {
			t.Fatal("invalid console response")
		}
	}
}
