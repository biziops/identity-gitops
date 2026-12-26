package delegation

import "slices"

// Snapshot is supplied by the authority, never decoded from an agent request.
// Scope keys and principal IDs are canonical within one cluster and tenant.
type Snapshot struct {
	Cluster, Tenant, Revision string
	Complete                  bool
	ValidFrom, ValidUntil     uint64
	Resources                 map[string]Policy
}

type Policy struct {
	Root  string
	Edges []Edge
	// Denied contains effective prohibitions, including inherited ones.
	Denied map[string][]string
}

type Edge struct {
	Hop
	CanDelegate bool
	Starts      uint64
}

// Intent is normalized from the provider's request and authenticated session.
// The provider determines whether the operation is billable and resolves Payer.
type Intent struct {
	Cluster, Tenant, Subject, Resource, Operation string
	Billable                                      bool
	Payer                                         string
}

type Preview struct {
	Revision, Reason string
	// Paths are for privileged explanations only, never bearer credentials.
	ActionPath, PaymentPath []Hop
}

func (s Snapshot) Preview(i Intent, now uint64) Preview {
	reject := func(reason string) Preview { return Preview{Revision: s.Revision, Reason: reason} }
	if !s.Complete || s.Revision == "" || now < s.ValidFrom || now >= s.ValidUntil {
		return reject("snapshot_unavailable")
	}
	if i.Cluster == "" || i.Tenant == "" || i.Cluster != s.Cluster || i.Tenant != s.Tenant {
		return reject("scope_mismatch")
	}
	if i.Subject == "" || i.Resource == "" || i.Operation == "" || i.Billable != (i.Payer != "") {
		return reject("invalid_intent")
	}
	action := s.Resources[i.Resource].resolve(i.Resource, i.Subject, i.Operation, now)
	if action == nil {
		return reject("operation_denied")
	}
	var payment []Hop
	if i.Billable {
		payment = s.Resources[i.Payer].resolve(i.Payer, i.Subject, "pay", now)
		if payment == nil {
			return reject("payment_denied")
		}
	}
	return Preview{Revision: s.Revision, Reason: "permitted", ActionPath: action, PaymentPath: payment}
}

func (p Policy) resolve(scope, target, op string, now uint64) []Hop {
	blocked := func(id string) bool { return slices.Contains(p.Denied[id], op) }
	if p.Root == "" || blocked(p.Root) || blocked(target) {
		return nil
	}
	next := make(map[string][]Edge)
	for _, e := range p.Edges {
		if e.Subject != "" && e.Scope == scope && e.Enabled && e.Starts <= now && now < e.Expires && slices.Contains(e.Operations, op) && !blocked(e.Subject) {
			next[e.Issuer] = append(next[e.Issuer], e)
		}
	}
	// Only expandable edges mark an intermediate principal visited.
	queue := []string{p.Root}
	via := map[string]Hop{p.Root: {}}
	for len(queue) > 0 {
		id := queue[0]
		queue = queue[1:]
		for _, e := range next[id] {
			if _, seen := via[e.Subject]; seen {
				continue
			}
			if e.Subject == target {
				path := []Hop{e.Hop}
				for id != p.Root {
					h := via[id]
					path = append(path, h)
					id = h.Issuer
				}
				slices.Reverse(path)
				if Evaluate(p.Root, target, scope, op, now, path) {
					return path
				}
				return nil
			}
			if e.CanDelegate {
				via[e.Subject] = e.Hop
				queue = append(queue, e.Subject)
			}
		}
	}
	return nil
}
