package delegation

import (
	"bufio"
	"encoding/json"
	"os"
	"testing"
)

func TestLeanPaths(t *testing.T) {
	name := os.Getenv("LEAN_PATH_CASES")
	if name == "" {
		t.Skip("run formal/assurance/check.py for differential checks")
	}
	f, err := os.Open(name)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	s := bufio.NewScanner(f)
	n, accepted := 0, 0
	for s.Scan() {
		var c struct {
			Path       []Hop
			Now        uint64
			Target, Op string
			Accepted   bool
		}
		if err := json.Unmarshal(s.Bytes(), &c); err != nil {
			t.Fatal(err)
		}
		n++
		if c.Accepted {
			accepted++
		}
		if Evaluate("root", c.Target, "resource", c.Op, c.Now, c.Path) != c.Accepted {
			t.Fatalf("Lean mismatch at case %d: %+v", n, c)
		}
	}
	if s.Err() != nil || n != 396 || accepted == 0 || accepted == n {
		t.Fatalf("invalid corpus %d/%d: %v", accepted, n, s.Err())
	}
}
