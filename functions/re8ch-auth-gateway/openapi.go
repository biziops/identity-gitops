package main

import (
	_ "embed"
	"strings"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

//go:embed openapi.yaml
var identityOpenAPI []byte

func identityOpenAPIResponse(origin string) nuclio.Response {
	return nuclio.Response{
		StatusCode:  200,
		ContentType: "application/yaml; charset=utf-8",
		Headers: map[string]interface{}{
			"Cache-Control":               "public, max-age=300",
			"Access-Control-Allow-Origin": origin,
			"X-Content-Type-Options":      "nosniff",
		},
		Body: identityOpenAPI,
	}
}

func identityOpenAPIMethodAllowed(path, method string) (bool, bool, string) {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) < 2 || parts[0] != "v2" {
		return false, false, ""
	}
	allowed := map[string]bool{}
	switch {
	case parts[1] == "users" && len(parts) == 2:
		allowed = map[string]bool{"GET": true, "POST": true}
	case parts[1] == "users" && len(parts) == 3:
		allowed = map[string]bool{"GET": true, "PATCH": true, "DELETE": true}
	case parts[1] == "organizations" && len(parts) == 2:
		allowed = map[string]bool{"GET": true, "POST": true}
	case parts[1] == "organizations" && len(parts) == 3:
		allowed = map[string]bool{"GET": true, "PATCH": true, "DELETE": true}
	case parts[1] == "organizations" && len(parts) == 4 && parts[3] == "members":
		allowed = map[string]bool{"GET": true, "POST": true}
	case parts[1] == "organizations" && len(parts) == 5 && parts[3] == "members":
		allowed = map[string]bool{"PATCH": true, "DELETE": true}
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
