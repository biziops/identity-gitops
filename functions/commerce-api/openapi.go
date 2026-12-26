package main

import (
	_ "embed"
	"strings"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

//go:embed openapi.yaml
var commerceOpenAPI []byte

func commerceOpenAPIResponse(origin string) nuclio.Response {
	return nuclio.Response{StatusCode: 200, ContentType: "application/yaml; charset=utf-8", Headers: map[string]interface{}{
		"Cache-Control": "public, max-age=300", "Access-Control-Allow-Origin": origin,
		"X-Content-Type-Options": "nosniff",
	}, Body: commerceOpenAPI}
}

func commerceOpenAPIMethodAllowed(path, method string) (bool, bool, string) {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	allowed := map[string]bool{}
	switch {
	case path == "/v1/crypto/channels" || path == "/v1/crypto/checkout" || len(parts) == 4 && strings.HasPrefix(path, "/v1/crypto/orders/"):
		allowed = map[string]bool{"GET": true}
	case path == "/v1/crypto/orders" || len(parts) == 5 && strings.HasPrefix(path, "/v1/crypto/orders/") && parts[4] == "receipts":
		allowed = map[string]bool{"POST": true}
	case path == "/v1/openapi.yaml" || path == "/v1/healthz" || path == "/v1/readyz" || path == "/v1/catalog" || path == "/v1/services" || path == "/v1/wallet":
		allowed = map[string]bool{"GET": true}
	case path == "/v1/orders":
		allowed = map[string]bool{"GET": true, "POST": true}
	case path == catalogPath || path == mcpPath || path == "/v1/service-orders" || path == "/v1/mini/service-orders":
		allowed = map[string]bool{"POST": true}
	case path == "/v1/admin/channels":
		allowed = map[string]bool{"GET": true}
	case len(parts) == 4 && parts[0] == "v1" && parts[1] == "admin" && parts[2] == "channels":
		allowed = map[string]bool{"PUT": true}
	case len(parts) == 3 && parts[0] == "v1" && parts[1] == "orders":
		allowed = map[string]bool{"GET": true}
	default:
		return false, false, ""
	}
	methods := make([]string, 0, len(allowed))
	for _, candidate := range []string{"GET", "POST", "PATCH", "DELETE"} {
		if allowed[candidate] {
			methods = append(methods, candidate)
		}
	}
	return true, allowed[method], strings.Join(methods, ", ")
}
