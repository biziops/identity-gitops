package main

import (
	"io"
	"log"
	"net/http"
	"os"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

// httpEvent adapts the existing payment handler to a regular Go HTTP server.
type httpEvent struct {
	nuclio.AbstractEvent
	request *http.Request
	body    []byte
}

func (e *httpEvent) GetBody() []byte                 { return e.body }
func (e *httpEvent) GetHeaderString(k string) string { return e.request.Header.Get(k) }
func (e *httpEvent) GetMethod() string               { return e.request.Method }
func (e *httpEvent) GetPath() string                 { return e.request.URL.Path }

func commerceHTTPHandler(w http.ResponseWriter, r *http.Request) {
	// WeChat notifications and order requests have no reason to exceed 1 MiB.
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	body, err := io.ReadAll(r.Body)
	if err != nil {
		http.Error(w, `{"error":"invalid_body"}`, http.StatusRequestEntityTooLarge)
		return
	}
	result := route(&httpEvent{request: r, body: body})
	for key, value := range result.Headers {
		if text, ok := value.(string); ok {
			w.Header().Set(key, text)
		}
	}
	if result.ContentType != "" {
		w.Header().Set("Content-Type", result.ContentType)
	}
	w.WriteHeader(result.StatusCode)
	_, _ = w.Write(result.Body)
}

func main() {
	addr := os.Getenv("COMMERCE_LISTEN_ADDR")
	if addr == "" {
		addr = ":8080"
	}
	server := &http.Server{
		Addr: addr, Handler: http.HandlerFunc(commerceHTTPHandler),
		ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 15 * time.Second,
		WriteTimeout: 300 * time.Second, IdleTimeout: 60 * time.Second,
	}
	log.Fatal(server.ListenAndServe())
}
