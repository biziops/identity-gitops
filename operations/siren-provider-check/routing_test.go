package main

import (
	"encoding/base64"
	"testing"
)

func TestFixedRoutingRecipient(t *testing.T) {
	ids := routingIDs{"ABCD23456789X", "APP-123456789", "ABC1234567", "DEF1234567"}
	enc, err := sealRouting(ids)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := base64.StdEncoding.DecodeString(string(enc))
	if err != nil || len(raw) < 384 {
		t.Fatal("invalid envelope")
	}
	for _, field := range []*string{&ids.App, &ids.Merchant, &ids.Subscription, &ids.Usage} {
		old := *field
		*field = "invalid"
		if _, err := sealRouting(ids); err == nil {
			t.Fatal("unvalidated metadata accepted")
		}
		*field = old
	}
	ids.Usage = ids.Subscription
	if _, err := sealRouting(ids); err == nil {
		t.Fatal("duplicate hook")
	}
}
