package main

import (
	"crypto/sha256"
	"fmt"
	"net/http"
	"os"
	"regexp"
	"strings"
)

type receiptSession struct {
	ID, Subscription, Customer, Invoice, Mode, Status, Currency string
	Livemode                                                    bool
	Amount                                                      int64  `json:"amount_total"`
	Payment                                                     string `json:"payment_status"`
}
type receiptInvoice struct {
	ID, Subscription, Customer, Status, Currency string
	Livemode                                     bool
	Paid                                         int64 `json:"amount_paid"`
	Remaining                                    int64 `json:"amount_remaining"`
	Parent                                       struct {
		Details struct{ Subscription string } `json:"subscription_details"`
	}
}

func fingerprint(s receiptSession) string {
	return fmt.Sprintf("%x", sha256.Sum256([]byte("siren-714:"+s.ID+":"+s.Subscription+":"+s.Customer)))
}
func matches(s receiptSession, i receiptInvoice) bool {
	sub := i.Subscription
	if sub == "" {
		sub = i.Parent.Details.Subscription
	}
	return s.Livemode && i.Livemode && strings.HasPrefix(s.ID, "cs_live_") &&
		strings.HasPrefix(s.Subscription, "sub_") && strings.HasPrefix(s.Customer, "cus_") &&
		strings.HasPrefix(s.Invoice, "in_") && s.Invoice == i.ID && s.Subscription == sub && s.Customer == i.Customer &&
		s.Status == "complete" && s.Mode == "subscription" && s.Payment == "paid" && i.Status == "paid" &&
		s.Currency == "usd" && i.Currency == "usd" && s.Amount == 900 && i.Paid == 900 && i.Remaining == 0
}

// No response bodies, provider identifiers or customer fields in logs.
func verifyReceipt(want string) bool {
	key := os.Getenv("STRIPE_KEY")
	if !strings.HasPrefix(key, "rk_live_") || !regexp.MustCompile("^[a-f0-9]{64}$").MatchString(want) {
		return false
	}
	get := func(path string, out any) bool {
		req, _ := http.NewRequest(http.MethodGet, "https://api.stripe.com/v1/"+path, nil)
		req.SetBasicAuth(key, "")
		return call(req, out)
	}
	var sessions struct{ Data []receiptSession }
	if !get("checkout/sessions?status=complete&limit=100", &sessions) {
		return false
	}
	for _, s := range sessions.Data {
		if fingerprint(s) != want || !regexp.MustCompile("^in_[A-Za-z0-9]+$").MatchString(s.Invoice) {
			continue
		}
		var i receiptInvoice
		return get("invoices/"+s.Invoice, &i) && matches(s, i)
	}
	return false
}
