package mgrrpc

import "testing"

func TestClassifyServicePromptAIConfigAsRead(t *testing.T) {
	if got := Classify("service_prompt_ai_config"); got != RouteRO {
		t.Fatalf("Classify(service_prompt_ai_config) = %q, want %q", got, RouteRO)
	}
}
