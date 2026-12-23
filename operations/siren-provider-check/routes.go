package main

import (
	"fmt"
	"net/http"
	"regexp"
)

const callback = "https://api.re8ch.com/payment/v1/webhooks/software/"

var paypalEvents = map[string][]string{
	"paypal":       {"BILLING.SUBSCRIPTION.ACTIVATED", "BILLING.SUBSCRIPTION.CANCELLED", "BILLING.SUBSCRIPTION.EXPIRED", "BILLING.SUBSCRIPTION.PAYMENT.FAILED", "PAYMENT.SALE.REFUNDED", "PAYMENT.SALE.COMPLETED"},
	"usage/paypal": {"CHECKOUT.ORDER.APPROVED", "PAYMENT.CAPTURE.COMPLETED", "PAYMENT.CAPTURE.REFUNDED", "VAULT.PAYMENT-TOKEN.DELETED"},
}

type hookEvent struct{ Name string }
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

func verifyRoutes(token string) bool {
	req, _ := http.NewRequest("GET", paypal+"/v1/notifications/webhooks", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	var result struct{ Webhooks []hook }
	if !call(req, &result) {
		fmt.Println("PayPal webhook discovery unavailable")
		return false
	}
	return routesReady(result.Webhooks)
}
