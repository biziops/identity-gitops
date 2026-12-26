package main

import (
	"strings"
	"testing"
)

func TestIdentityOpenAPIIsPublicAndDocumentsLifecycle(t *testing.T) {
	response := route(&testEvent{method: "GET", path: "/auth/v2/openapi.yaml"})
	if response.StatusCode != 200 || response.ContentType != "application/yaml; charset=utf-8" {
		t.Fatalf("unexpected schema response: %d %s", response.StatusCode, response.ContentType)
	}
	body := string(response.Body)
	for _, operation := range []string{"createUser", "getUser", "listUsers", "updateUser", "confirmUserEmail", "setUserPassword", "deleteUser", "createOrganization", "archiveOrganization"} {
		if !strings.Contains(body, "operationId: "+operation) {
			t.Errorf("missing operation %s", operation)
		}
	}
}
