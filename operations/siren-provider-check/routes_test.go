package main

import "testing"

func TestBoundRoutes(t *testing.T) {
	a := hook{"ABC123456", callback + "paypal", []hookEvent{{"*"}}}
	b := hook{"DEF123456", callback + "usage/paypal", nil}
	for _, n := range paypalEvents["usage/paypal"] {
		b.Events = append(b.Events, hookEvent{n})
	}
	if !routesReady([]hook{a, b}) {
		t.Fatal("valid routes denied")
	}
	for _, bad := range []hook{{a.ID, b.URL, b.Events}, {b.ID, b.URL + "/", b.Events}, {b.ID, b.URL, b.Events[1:]}, {"", b.URL, b.Events}} {
		if routesReady([]hook{a, bad}) {
			t.Fatal("invalid route accepted")
		}
	}
	if routesReady([]hook{a, b, b}) || routesReady([]hook{a}) {
		t.Fatal("ambiguous or missing")
	}
}

func TestExistingRoutesSkipped(t *testing.T) {
	if !registerMissing("", []hook{{URL: callback + "paypal"}, {URL: callback + "usage/paypal"}}) {
		t.Fatal("existing routes must be left unchanged")
	}
}
