// Package userhub serves the console shipped in the attested gateway image.
package userhub

import (
	"bytes"
	"crypto/sha256"
	_ "embed"
	"encoding/base64"
	"net/http"
)

//go:embed index.html
var document []byte

func scriptPolicy() string {
	_, rest, found := bytes.Cut(document, []byte("<script>"))
	script, _, closed := bytes.Cut(rest, []byte("</script>"))
	if !found || !closed || bytes.Count(document, []byte("<script>")) != 1 {
		return "'none'"
	}
	hash := sha256.Sum256(script)
	return "'sha256-" + base64.StdEncoding.EncodeToString(hash[:]) + "'"
}

func Register(mux *http.ServeMux) {
	policy := "default-src 'none'; script-src " + scriptPolicy() + "; style-src 'unsafe-inline'; connect-src 'self' https://db-ro.re8ch.com https://api.re8ch.com https://tools.service.re8ch.com/tenant-native/billing/usage; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
	mux.HandleFunc("GET /auth/userhub", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store, no-transform")
		w.Header().Set("Content-Security-Policy", policy)
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("X-Robots-Tag", "noindex")
		w.Write(document)
	})
}
