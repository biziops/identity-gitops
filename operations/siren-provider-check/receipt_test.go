package main

import "testing"

func TestReceipt(t *testing.T) {
	s := receiptSession{ID: "cs_live_example", Subscription: "sub_example", Customer: "cus_example", Invoice: "in_example", Livemode: true, Amount: 900, Payment: "paid", Mode: "subscription", Status: "complete", Currency: "usd"}
	i := receiptInvoice{ID: s.Invoice, Customer: s.Customer, Subscription: s.Subscription, Livemode: true, Paid: 900, Status: "paid", Currency: "usd"}
	if !matches(s, i) {
		t.Fatal("matching invoice rejected")
	}
	i.Subscription = ""
	i.Parent.Details.Subscription = s.Subscription
	if !matches(s, i) {
		t.Fatal("nested subscription rejected")
	}
	for _, bad := range []func(*receiptInvoice){func(x *receiptInvoice) { x.Customer = "other" }, func(x *receiptInvoice) { x.Paid = 0 }, func(x *receiptInvoice) { x.Status = "void" }, func(x *receiptInvoice) { x.Remaining = 900 }, func(x *receiptInvoice) { x.Livemode = false }, func(x *receiptInvoice) { x.Parent.Details.Subscription = "other" }} {
		copy := i
		bad(&copy)
		if matches(s, copy) {
			t.Fatal("invalid receipt accepted")
		}
	}
}
