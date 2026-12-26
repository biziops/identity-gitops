package main

import "testing"

func TestMetaCallbackRejectsMissingOrMismatchedState(t *testing.T) {
	for _, provider := range []string{"facebook", "instagram"} {
		resp := v2MetaCallback(&testEvent{method: "GET", path: "/v2/platform/callback/" + provider, url: "https://api.re8ch.com/auth/v2/platform/callback/" + provider + "?code=fake&state=fake"}, provider)
		if resp.StatusCode != 400 {
			t.Fatalf("%s: status = %d", provider, resp.StatusCode)
		}
	}
}
