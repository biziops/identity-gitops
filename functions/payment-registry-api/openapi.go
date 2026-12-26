package main

import (
	_ "embed"
	"strings"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

//go:embed openapi.yaml
var paymentOpenAPI []byte

func paymentOpenAPIResponse(origin string) nuclio.Response {
	return nuclio.Response{StatusCode: 200, ContentType: "application/yaml; charset=utf-8", Headers: map[string]interface{}{
		"Cache-Control": "public, max-age=300", "Access-Control-Allow-Origin": origin,
		"X-Content-Type-Options": "nosniff",
	}, Body: paymentOpenAPI}
}

func paymentOpenAPIMethodAllowed(path, method string) (bool, bool, string) {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	allowed := map[string]bool{}
	switch {
	case path == "/v1/openapi.yaml" || path == "/v1/healthz" || path == "/v1/readyz":
		allowed = map[string]bool{"GET": true}
	case path == "/v1/software-access":
		allowed = map[string]bool{"GET": true}
	case path == "/v1/software-usage-checkouts" || path == "/v1/webhooks/software/usage/stripe" || path == "/v1/webhooks/software/usage/paypal" || path == "/v1/software-checkouts" || path == "/v1/software-access/provider" || path == "/v1/webhooks/software/stripe" || path == "/v1/webhooks/software/paypal":
		allowed = map[string]bool{"POST": true}
	case path == "/v1/sandbox/topup-channels":
		allowed = map[string]bool{"GET": true}
	case path == "/v1/payments":
		allowed = map[string]bool{"GET": true, "POST": true}
	case path == "/v1/sandbox/software-checkouts" || path == "/v1/webhooks/stripe" || path == "/v1/webhooks/paypal":
		allowed = map[string]bool{"POST": true}
	case len(parts) == 3 && parts[0] == "v1" && parts[1] == "payments":
		allowed = map[string]bool{"GET": true}
	case path == "/v1/credits/services":
		allowed = map[string]bool{"GET": true, "POST": true, "PATCH": true}
	case path == "/v1/credits/service-prices" || path == "/v1/credits/service-health" || path == "/v1/credits/service-quotes":
		allowed = map[string]bool{"POST": true}
	case path == "/v1/credits/wallets":
		allowed = map[string]bool{"GET": true, "POST": true}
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
