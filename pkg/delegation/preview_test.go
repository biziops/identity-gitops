package delegation

import "testing"

func TestPreview(t *testing.T) {
	edge := func(a, b, r, op string) Edge {
		return Edge{Hop: Hop{Issuer: a, Subject: b, Scope: r, Operations: []string{op}, Enabled: true, Expires: 20}, CanDelegate: true}
	}
	a := edge("owner", "team", "service", "run")
	b := edge("team", "agent", "service", "run")
	pay := edge("finance", "agent", "wallet", "pay")
	s := Snapshot{Tenant: "org", Cluster: "east", Complete: true, Revision: "v1", ValidFrom: 1, ValidUntil: 30, Resources: map[string]Policy{
		"service": {Root: "owner", Edges: []Edge{a, b, edge("team", "owner", "service", "run")}, Denied: map[string][]string{}},
		"wallet":  {Root: "finance", Edges: []Edge{pay}},
	}}
	i := Intent{Cluster: "east", Tenant: "org", Resource: "service", Operation: "run", Subject: "agent", Billable: true, Payer: "wallet"}
	check := func(want string) {
		t.Helper()
		got := s.Preview(i, 5)
		if got.Reason != want || (want != "permitted" && (got.ActionPath != nil || got.PaymentPath != nil)) {
			t.Fatalf("%s: %+v", want, got)
		}
	}
	check("permitted")
	if p := s.Preview(i, 5); len(p.ActionPath) != 2 || len(p.PaymentPath) != 1 {
		t.Fatal(p)
	}
	i.Tenant = "other"
	check("scope_mismatch")
	i.Tenant = "org"
	i.Cluster = "west"
	check("scope_mismatch")
	i.Cluster = "east"
	s.Complete = false
	check("snapshot_unavailable")
	s.Complete = true
	s.ValidUntil = 5
	check("snapshot_unavailable")
	s.ValidUntil = 30
	s.Resources["wallet"].Edges[0].Enabled = false
	check("payment_denied")
	i.Payer = ""
	check("invalid_intent")
	i.Billable = false
	check("permitted")
	p := s.Resources["service"]
	p.Denied["team"] = []string{"run"}
	check("operation_denied")
	delete(p.Denied, "team")
	p.Edges[0].CanDelegate = false
	check("operation_denied")
	p.Edges = append(p.Edges, a)
	s.Resources["service"] = p
	check("permitted")
	p.Edges[1].Starts = 6
	check("operation_denied")
	p.Edges[1].Starts = 0
	p.Edges[1].Expires = 5
	check("operation_denied")
	p.Edges[1] = b
	p.Edges[3].Enabled = false
	check("operation_denied")
}
