// Package delegation checks ordered, provider-resolved grants. A valid path
// alone does not establish issuer authority, deny policy or payer consent.
package delegation

import "slices"

type Hop struct {
	Issuer, Subject, Scope string
	Expires                uint64
	Enabled                bool
	Operations             []string
}

func Evaluate(root, target, scope, operation string, now uint64, path []Hop) bool {
	if len(path) == 0 {
		return false
	}
	seen := map[string]bool{root: true}
	current := root
	for _, h := range path {
		if !h.Enabled || now >= h.Expires || h.Issuer != current || seen[h.Subject] || h.Scope != scope || !slices.Contains(h.Operations, operation) {
			return false
		}
		seen[h.Subject] = true
		current = h.Subject
	}
	return current == target
}
