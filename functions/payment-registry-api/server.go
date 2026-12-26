package main

import (
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

type registryHTTPEvent struct {
	nuclio.AbstractEvent
	request *http.Request
	body    []byte
}

func (e *registryHTTPEvent) GetBody() []byte                 { return e.body }
func (e *registryHTTPEvent) GetHeaderString(k string) string { return e.request.Header.Get(k) }
func (e *registryHTTPEvent) GetMethod() string               { return e.request.Method }
func (e *registryHTTPEvent) GetPath() string                 { return e.request.URL.Path }
func (e *registryHTTPEvent) GetURL() string                  { return e.request.URL.RequestURI() }

func registryHTTPHandler(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	body, err := io.ReadAll(r.Body)
	if err != nil {
		http.Error(w, `{"error":"invalid_body"}`, http.StatusRequestEntityTooLarge)
		return
	}
	result, err := Handler(nil, &registryHTTPEvent{request: r, body: body})
	if err != nil {
		http.Error(w, `{"error":"internal_error"}`, http.StatusInternalServerError)
		return
	}
	response, ok := result.(nuclio.Response)
	if !ok {
		http.Error(w, `{"error":"internal_error"}`, http.StatusInternalServerError)
		return
	}
	for key, value := range response.Headers {
		if text, ok := value.(string); ok {
			w.Header().Set(key, text)
		}
	}
	if response.ContentType != "" {
		w.Header().Set("Content-Type", response.ContentType)
	}
	w.WriteHeader(response.StatusCode)
	_, _ = w.Write(response.Body)
}

func main() {
	if len(os.Args) == 2 && os.Args[1] == "settle-usage" {
		result, err := settleUsageOnce(time.Now().UTC().Truncate(time.Hour), 500)
		if err != nil {
			log.Fatal(err)
		}
		encoded, _ := json.Marshal(result)
		fmt.Println(string(encoded))
		return
	}
	addr := os.Getenv("PAYMENT_LISTEN_ADDR")
	if addr == "" {
		addr = ":8080"
	}
	server := &http.Server{
		Addr: addr, Handler: http.HandlerFunc(registryHTTPHandler),
		ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 15 * time.Second,
		WriteTimeout: 30 * time.Second, IdleTimeout: 60 * time.Second,
	}
	log.Fatal(server.ListenAndServe())
}

func settleUsageOnce(before time.Time, limit int) (map[string]any, error) {
	return billingWriteRPC("billing_usage_settle_hour", map[string]any{
		"p_before": before.UTC().Format(time.RFC3339), "p_limit": limit})
}
