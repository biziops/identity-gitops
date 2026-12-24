package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"regexp"
)

const callback = "https://api.re8ch.com/payment/v1/webhooks/software/"

var paypalEvents = map[string][]string{
	"paypal":       {"BILLING.SUBSCRIPTION.ACTIVATED", "BILLING.SUBSCRIPTION.CANCELLED", "BILLING.SUBSCRIPTION.EXPIRED", "BILLING.SUBSCRIPTION.PAYMENT.FAILED", "PAYMENT.SALE.REFUNDED", "PAYMENT.SALE.COMPLETED"},
	"usage/paypal": {"CHECKOUT.ORDER.APPROVED", "PAYMENT.CAPTURE.COMPLETED", "PAYMENT.CAPTURE.REFUNDED", "VAULT.PAYMENT-TOKEN.DELETED"},
}

type hookEvent struct {
	Name string `json:"name"`
}
type hook struct {
	ID, URL string
	Events  []hookEvent `json:"event_types"`
}

var hookID = regexp.MustCompile("^[A-Z0-9]{8,64}$")

func routesReady(hooks []hook) bool {
	seen := map[string]bool{}
	ready := true
	for _, suffix := range []string{"paypal", "usage/paypal"} {
		matches := 0
		for _, h := range hooks {
			if h.URL != callback+suffix {
				continue
			}
			matches++
			if !hookID.MatchString(h.ID) || seen[h.ID] {
				ready = false
				fmt.Println(suffix, "invalid or repeated ID")
			}
			seen[h.ID] = true
			enabled := map[string]bool{}
			for _, e := range h.Events {
				enabled[e.Name] = true
			}
			for _, name := range paypalEvents[suffix] {
				if !enabled[name] && !enabled["*"] {
					ready = false
					fmt.Println(suffix, "missing event", name)
				}
			}
		}
		fmt.Println(suffix, "exact endpoint count", matches)
		if matches != 1 {
			ready = false
		}
	}
	return ready
}

func readRoutes(token string) ([]hook, bool) {
	req, _ := http.NewRequest("GET", paypal+"/v1/notifications/webhooks", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	var result struct{ Webhooks []hook }
	if !call(req, &result) || result.Webhooks == nil {
		fmt.Println("PayPal webhook discovery unavailable")
		return nil, false
	}
	return result.Webhooks, true
}

func registerMissing(token string, hooks []hook) bool {
	for _, suffix := range []string{"paypal", "usage/paypal"} {
		url := callback + suffix
		found := false
		for _, h := range hooks {
			if h.URL == url {
				found = true
			}
		}
		if found {
			continue
		}
		events := []hookEvent{}
		for _, n := range paypalEvents[suffix] {
			events = append(events, hookEvent{n})
		}
		payload, _ := json.Marshal(map[string]any{"url": url, "event_types": events})
		req, _ := http.NewRequest("POST", paypal+"/v1/notifications/webhooks", bytes.NewReader(payload))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Authorization", "Bearer "+token)
		resp, err := client.Do(req)
		if err != nil {
			return false
		}
		resp.Body.Close()
		fmt.Println(suffix, "registration status", resp.StatusCode)
		if resp.StatusCode != http.StatusCreated {
			return false
		}
	}
	return true
}

func verifyRoutes(token string) bool {
	hooks, ok := readRoutes(token)
	if !ok {
		return false
	}
	if os.Getenv("REGISTER_MISSING") == "true" {
		// A failed POST can still commit. Always verify with a fresh list, never replay it.
		registerMissing(token, hooks)
		hooks, ok = readRoutes(token)
	}
	if !ok || !routesReady(hooks) {
		return false
	}
	routes := map[string]string{}
	for _, h := range hooks {
		switch h.URL {
		case callback + "paypal":
			routes["paypal_webhook_id"] = h.ID
		case callback + "usage/paypal":
			routes["paypal_usage_webhook_id"] = h.ID
		}
	}
	if os.Getenv("BIND_ROUTING") == "true" {
		return deliverRouting(routes)
	}
	data, err := json.Marshal(routes)
	return err == nil && os.WriteFile("routes.json", data, 0600) == nil
}
