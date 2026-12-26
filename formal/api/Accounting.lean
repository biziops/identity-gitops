import Std

/- Integer minor units; a model of posting semantics, not a proof of PostgreSQL,
   provider callbacks, or the production binary. SQL/API refinement is separate. -/
namespace Biziops

structure Balances where
  wallet : Int
  escrow : Int
  supplier : Int
  deriving DecidableEq

def total (s : Balances) : Int := s.wallet + s.escrow + s.supplier
def reserve (s : Balances) (n : Int) : Balances :=
  ⟨s.wallet - n, s.escrow + n, s.supplier⟩
def settle (s : Balances) (n : Int) : Balances :=
  ⟨s.wallet, s.escrow - n, s.supplier + n⟩
def release (s : Balances) (n : Int) : Balances :=
  ⟨s.wallet + n, s.escrow - n, s.supplier⟩
def refund (s : Balances) (n : Int) : Balances :=
  ⟨s.wallet + n, s.escrow, s.supplier - n⟩

theorem reserve_balanced (s : Balances) (n : Int) : total (reserve s n) = total s := by
  simp [total, reserve]; omega
theorem settle_balanced (s : Balances) (n : Int) : total (settle s n) = total s := by
  simp [total, settle]; omega
theorem release_balanced (s : Balances) (n : Int) : total (release s n) = total s := by
  simp [total, release]; omega
theorem refund_balanced (s : Balances) (n : Int) : total (refund s n) = total s := by
  simp [total, refund]; omega
theorem reserve_nonnegative (s : Balances) (n : Int)
    (hn : 0 ≤ n) (hw : n ≤ s.wallet) (he : 0 ≤ s.escrow) :
    0 ≤ (reserve s n).wallet ∧ 0 ≤ (reserve s n).escrow := by
  simp [reserve]; omega
theorem reserve_release (s : Balances) (n : Int) : release (reserve s n) n = s := by
  cases s; simp [release, reserve]
theorem settle_refund (s : Balances) (n : Int) :
    refund (settle (reserve s n) n) n = s := by
  cases s; simp [reserve, settle, refund]
theorem cumulative_refund_bound (captured previous next : Int)
    (hp : 0 ≤ previous) (_hn : 0 ≤ next) (h : previous + next ≤ captured) :
    next ≤ captured ∧ previous + next ≤ captured := by omega

structure Posting where
  source : String
  debit : String
  credit : String
  amount : Int
  deriving DecidableEq

inductive Outcome where
  | inserted | replay | conflict
  deriving DecidableEq

def post (journal : List Posting) (p : Posting) : Outcome × List Posting :=
  match journal.find? (fun old => old.source == p.source) with
  | none => (.inserted, p :: journal)
  | some old => (if old = p then .replay else .conflict, journal)

theorem replay_no_new_posting (journal : List Posting) (p : Posting)
    (h : journal.find? (fun old => old.source == p.source) = some p) :
    post journal p = (.replay, journal) := by simp [post, h]
theorem conflict_no_mutation (journal : List Posting) (p old : Posting)
    (h : journal.find? (fun entry => entry.source == p.source) = some old)
    (different : old ≠ p) : post journal p = (.conflict, journal) := by
  simp [post, h, different]

end Biziops
