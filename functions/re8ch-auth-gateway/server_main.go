//go:build server

package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"syscall"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
	"re8ch/product/userhub"
)

type httpEvent struct {
	req  *http.Request
	body []byte
}

func (e *httpEvent) GetID() nuclio.ID                                  { return nuclio.ID(time.Now().Format(time.RFC3339Nano)) }
func (e *httpEvent) SetID(nuclio.ID)                                   {}
func (e *httpEvent) SetTriggerInfoProvider(nuclio.TriggerInfoProvider) {}
func (e *httpEvent) GetTriggerInfo() nuclio.TriggerInfoProvider        { return nil }
func (e *httpEvent) GetContentType() string                            { return e.req.Header.Get("Content-Type") }
func (e *httpEvent) GetBody() []byte                                   { return e.body }
func (e *httpEvent) GetBodyObject() interface{}                        { return e.body }
func (e *httpEvent) GetHeader(name string) interface{}                 { return e.GetHeaderString(name) }
func (e *httpEvent) GetHeaderByteSlice(name string) []byte             { return []byte(e.GetHeaderString(name)) }
func (e *httpEvent) GetHeaderString(name string) string                { return e.req.Header.Get(name) }
func (e *httpEvent) GetHeaderInt(name string) (int, error) {
	return strconv.Atoi(e.req.Header.Get(name))
}
func (e *httpEvent) GetHeaders() map[string]interface{} {
	headers := make(map[string]interface{}, len(e.req.Header))
	for key, values := range e.req.Header {
		if len(values) == 1 {
			headers[key] = values[0]
		} else {
			headers[key] = values
		}
	}
	return headers
}
func (e *httpEvent) GetField(string) interface{}       { return nil }
func (e *httpEvent) GetFieldByteSlice(string) []byte   { return nil }
func (e *httpEvent) GetFieldString(string) string      { return "" }
func (e *httpEvent) GetFieldInt(string) (int, error)   { return 0, nil }
func (e *httpEvent) GetFields() map[string]interface{} { return map[string]interface{}{} }
func (e *httpEvent) GetTimestamp() time.Time           { return time.Now() }
func (e *httpEvent) GetPath() string {
	// Keep escaped delimiters inside the path until routing separates the query.
	return e.req.URL.RequestURI()
}
func (e *httpEvent) GetURL() string {
	scheme := e.req.Header.Get("X-Forwarded-Proto")
	if scheme == "" {
		scheme = "http"
	}
	host := e.req.Header.Get("X-Forwarded-Host")
	if host == "" {
		host = e.req.Host
	}
	return scheme + "://" + host + e.GetPath()
}
func (e *httpEvent) GetMethod() string      { return e.req.Method }
func (e *httpEvent) GetShardID() int        { return 0 }
func (e *httpEvent) GetTotalNumShards() int { return 0 }
func (e *httpEvent) GetType() string        { return "" }
func (e *httpEvent) GetTypeVersion() string { return "" }
func (e *httpEvent) GetVersion() string     { return "" }
func (e *httpEvent) GetLastInBatch() bool   { return true }
func (e *httpEvent) GetOffset() int         { return 0 }
func (e *httpEvent) GetTopic() string       { return "" }

func main() {
	if err := warmSMTP(); err != nil {
		log.Print("SMTP preconnect unavailable")
	}
	go maintainSMTP()
	go maintainManagedAdminAgentSessions(context.Background())
	addr := ":" + env("PORT", "8080")
	mux := http.NewServeMux()
	userhub.Register(mux)
	if file := os.Getenv("WORKLOAD_INPUT_GRANTS_FILE"); file != "" {
		mux.HandleFunc("POST /auth/v1/workload-input-decision", inputDecisionHandler(file, reviewInstallation))
	}
	if os.Getenv("IDENTITY_JOB_GRANTS") != "" {
		mux.HandleFunc("POST /auth/v1/job-decision", jobDecisionHandler())
	}
	if os.Getenv("INSTALLATION_IDENTITY_FILE") != "" {
		mux.HandleFunc("POST /internal/v1/installation/identity", installationIdentity)
	}
	if os.Getenv("INSTALLATION_GRANT_FILE") != "" {
		mux.HandleFunc("POST /internal/v1/installation/decision", installationDecision)
	}
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		body, err := readRequestBody(r)
		if err != nil {
			http.Error(w, "failed to read request body", http.StatusBadRequest)
			return
		}
		resp := route(&httpEvent{req: r, body: body})
		for key, value := range resp.Headers {
			switch typed := value.(type) {
			case []string:
				for _, item := range typed {
					w.Header().Add(key, item)
				}
			case []interface{}:
				for _, item := range typed {
					w.Header().Add(key, stringifyHeader(item))
				}
			default:
				w.Header().Set(key, stringifyHeader(typed))
			}
		}
		if resp.ContentType != "" {
			w.Header().Set("Content-Type", resp.ContentType)
		}
		status := resp.StatusCode
		if status == 0 {
			status = http.StatusOK
		}
		w.WriteHeader(status)
		_, _ = w.Write(resp.Body)
	})

	server := &http.Server{
		Addr:              addr,
		Handler:           mux,
		ReadHeaderTimeout: 10 * time.Second,
	}
	log.Printf("re8ch-auth-gateway listening on %s", addr)
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	listener, err := net.Listen("tcp", addr)
	if err == nil {
		err = serveUntilStopped(ctx, server, listener, 30*time.Second)
	}
	if err != nil {
		log.Printf("server stopped: %v", err)
		os.Exit(1)
	}
}

func readRequestBody(r *http.Request) ([]byte, error) {
	if r.Body == nil {
		return nil, nil
	}
	defer r.Body.Close()
	body, err := io.ReadAll(io.LimitReader(r.Body, (2<<20)+1))
	if err != nil {
		return nil, err
	}
	if len(body) > 2<<20 {
		return nil, fmt.Errorf("request body too large")
	}
	return body, nil
}

func stringifyHeader(value interface{}) string {
	return fmt.Sprint(value)
}

// Stop accepting requests, then allow existing requests to finish before exit.
func serveUntilStopped(ctx context.Context, server *http.Server, listener net.Listener, grace time.Duration) error {
	result := make(chan error, 1)
	go func() { result <- server.Serve(listener) }()
	select {
	case err := <-result:
		if errors.Is(err, http.ErrServerClosed) {
			return nil
		}
		return err
	case <-ctx.Done():
		drain, cancel := context.WithTimeout(context.Background(), grace)
		defer cancel()
		if err := server.Shutdown(drain); err != nil {
			_ = server.Close()
			return err
		}
		err := <-result
		if errors.Is(err, http.ErrServerClosed) {
			return nil
		}
		return err
	}
}
