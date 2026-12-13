package main

import (
	"encoding/json"
	"testing"
)

func TestCreditAtomsNeverPassThroughFloat(t *testing.T) {
	fields := map[string]string{"amount": "atoms", "quantity": "quantity"}
	args, ok := ledgerRequest([]byte(`{"amount":"9007199254740993","quantity":"1234.567890123"}`), fields)
	if !ok || args["p_amount"] != "9007199254740993" || args["p_quantity"] != "1234.567890123" {
		t.Fatalf("lost exact input: %#v", args)
	}
	out := exactResponse(map[string]any{"amount": json.Number("9007199254740993"), "quantity": json.Number("1234.567890123")}).(map[string]any)
	if out["amount"] != "9007199254740993" || out["quantity"] != "1234.567890123" {
		t.Fatal(out)
	}
	for _, body := range []string{
		`{"amount":9007199254740993,"quantity":"1"}`,
		`{"amount":"9223372036854775808","quantity":"1"}`,
		`{"amount":"1","quantity":"0.0000000001"}`,
		`{"amount":"1","quantity":"NaN"}`,
		`{"amount":"1","quantity":"1","actor":"forged"}`,
		`{"amount":"1","quantity":"1"} {}`,
	} {
		if _, ok := ledgerRequest([]byte(body), fields); ok {
			t.Fatalf("accepted ambiguous or forged input: %s", body)
		}
	}
}

func TestProviderPermissionIsRequiredForRefunds(t *testing.T) {
	op, _, ok := ledgerOperationFor("POST", "/v1/bifurcate/measurements/00000000-0000-0000-0000-000000000001/refunds")
	if !ok || !op.provider || op.read {
		t.Fatal("refund must derive provider authority from verified identity")
	}
}

func TestJournalIsReadOnly(t *testing.T) {
	path := "/v1/credit-ledger/wallets/00000000-0000-0000-0000-000000000001/journal/available/start"
	op, _, ok := ledgerOperationFor("GET", path)
	if !ok || !op.read || op.rpc != "credit_journal_page" || op.pathArg != "p_wallet" {
		t.Fatal(op)
	}
	if _, _, ok = ledgerOperationFor("POST", path); ok {
		t.Fatal("mutation accepted")
	}
}
