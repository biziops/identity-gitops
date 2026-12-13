package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
	"re8ch/pkg/pgrstjwt"
)

var exactAtoms = regexp.MustCompile(`^(0|[1-9][0-9]{0,18})$`)

var exactMeasurement = regexp.MustCompile(`^(0|[1-9][0-9]{0,20})(\.[0-9]{1,9})?$`)

type ledgerOperation struct {
	rpc      string
	fields   map[string]string
	pathArg  string
	read     bool
	provider bool
	status   int
}

func ledgerOperationFor(method, path string) (ledgerOperation, string, bool) {
	op := ledgerOperation{status: 200}
	switch method + " " + path {
	case "POST /v1/credit-ledger/wallets":
		op.rpc = "credit_wallet_ensure"
		op.fields = map[string]string{"owner_kind": "text", "owner_ref": "optional", "unit": "text"}
		op.status = 201
	case "POST /v1/credit-ledger/funds-pools":
		op.rpc = "funds_pool_create"
		op.provider = true
		op.fields = map[string]string{"owner_account": "uuid", "name": "text"}
		op.status = 201
	case "POST /v1/credit-ledger/exchange-quotes":
		op.rpc = "credit_exchange_quote"
		op.provider = true
		op.fields = map[string]string{"pool": "uuid", "from": "text", "to": "text", "numerator": "atoms", "denominator": "atoms", "expires": "time"}
		op.status = 201
	case "POST /v1/credit-ledger/exchanges":
		op.rpc = "credit_exchange_execute"
		op.fields = map[string]string{"quote": "uuid", "from_account": "uuid", "to_account": "uuid", "amount": "atoms"}
		op.status = 201
	case "POST /v1/bifurcate/models":
		op.rpc = "bifurcate_model_register"
		op.provider = true
		op.fields = map[string]string{"owner_account": "uuid", "name": "text", "revision": "text", "meter": "text", "measurement_unit": "text", "bundle_quantity": "quantity", "price_atoms": "atoms", "public": "bool"}
		op.status = 201
	case "POST /v1/bifurcate/quotas":
		op.rpc = "bifurcate_quota_create"
		op.fields = map[string]string{"model": "uuid", "wallet": "uuid", "resource_ref": "text", "capacity": "quantity", "starts": "time", "ends": "time", "allow_provider": "bool", "budget_atoms": "atoms"}
		op.status = 201
	case "POST /v1/bifurcate/measurements":
		op.rpc = "bifurcate_measurement_record"
		op.fields = map[string]string{"quota": "uuid", "event_id": "text", "quantity": "quantity", "start": "time", "end": "time", "evidence_sha256": "text"}
		op.status = 201
	case "GET /v1/bifurcate/resource-quotas":
		op.rpc = "bifurcate_resource_quotas"
		op.read = true
	}
	if op.rpc != "" {
		return op, "", true
	}
	parts := strings.Split(strings.Trim(path, "/"), "/")
	if len(parts) < 4 {
		return op, "", false
	}
	id := parts[3]
	if parts[0] != "v1" {
		return op, "", false
	}
	if parts[1] == "credit-ledger" && parts[2] == "wallets" {
		op.pathArg = "p_wallet"
		if method == "GET" && len(parts) == 7 && parts[4] == "journal" {
			op.rpc = "credit_journal_page"
			op.read = true
		}
		if method == "GET" && len(parts) == 4 {
			op.rpc = "credit_wallet_read"
			op.read = true
		}
		if method == "GET" && len(parts) == 5 && parts[4] == "reconciliation" {
			op.rpc = "credit_reconcile"
			op.read = true
		}
	}
	if parts[1] == "credit-ledger" && parts[2] == "funds-pools" {
		op.pathArg = "p_pool"
		if method == "GET" && (len(parts) == 4 || len(parts) == 5 && parts[4] == "reconciliation") {
			op.rpc = "funds_pool_read"
			op.read = true
		}
		if method == "POST" && len(parts) == 5 && (parts[4] == "deposits" || parts[4] == "withdrawals") {
			op.rpc = "funds_pool_deposit"
			op.provider = true
			if parts[4] == "withdrawals" {
				op.rpc = "funds_pool_withdraw"
				op.provider = true
			}
			op.fields = map[string]string{"wallet": "uuid", "amount": "atoms"}
			op.status = 201
		}
	}

	if parts[1] == "bifurcate" {
		switch parts[2] {
		case "models":
			if method == "GET" && len(parts) == 4 {
				op.rpc = "bifurcate_model_read"
				op.pathArg = "p_model"
				op.read = true
			}
		case "quotas":
			op.pathArg = "p_quota"
			if method == "GET" && len(parts) == 4 {
				op.rpc = "bifurcate_quota_read"
				op.read = true
			}
			if method == "GET" && len(parts) == 5 && parts[4] == "reconciliation" {
				op.rpc = "bifurcate_quota_reconcile"
				op.read = true
			}
			if method == "POST" && len(parts) == 5 && parts[4] == "close" {
				op.rpc = "bifurcate_quota_close"
			}
		case "measurements":
			op.pathArg = "p_measurement"
			if method == "POST" && len(parts) == 5 && parts[4] == "settle" {
				op.rpc = "bifurcate_measurement_settle"
			}
			if method == "POST" && len(parts) == 5 && parts[4] == "refunds" {
				op.rpc = "bifurcate_measurement_refund"
				op.provider = true
				op.fields = map[string]string{"amount": "atoms"}
				op.status = 201
			}
		}
	}
	return op, id, op.rpc != ""
}

// Exact decimal strings keep quantities and monetary atoms out of IEEE-754.
func ledgerRequest(body []byte, fields map[string]string) (map[string]any, bool) {
	var raw map[string]json.RawMessage
	if len(bytes.TrimSpace(body)) == 0 {
		raw = map[string]json.RawMessage{}
	} else {
		decoder := json.NewDecoder(bytes.NewReader(body))
		if decoder.Decode(&raw) != nil || raw == nil {
			return nil, false
		}
		var extra any
		if decoder.Decode(&extra) != io.EOF {
			return nil, false
		}
	}
	for key := range raw {
		if _, ok := fields[key]; !ok {
			return nil, false
		}
	}
	out := map[string]any{}
	for key, kind := range fields {
		value, exists := raw[key]
		if kind == "bool" {
			var b bool
			if exists && (bytes.Equal(bytes.TrimSpace(value), []byte("null")) || json.Unmarshal(value, &b) != nil) {
				return nil, false
			}
			out["p_"+key] = b
			continue
		}
		var text string
		if !exists {
			if kind == "optional" {
				out["p_"+key] = ""
				continue
			}
			return nil, false
		}
		if json.Unmarshal(value, &text) != nil || text == "" || len(text) > 1000 {
			return nil, false
		}
		switch kind {
		case "uuid":
			if _, err := creditsUser(text); err != nil || strings.HasPrefix(text, "re8ch:") {
				return nil, false
			}
		case "atoms":
			if _, err := strconv.ParseInt(text, 10, 64); err != nil || !exactAtoms.MatchString(text) {
				return nil, false
			}
		case "quantity":
			if !exactMeasurement.MatchString(text) {
				return nil, false
			}
		case "time":
			if _, err := time.Parse(time.RFC3339Nano, text); err != nil {
				return nil, false
			}
		}
		out["p_"+key] = text
	}
	return out, true
}

func exactResponse(value any) any {
	switch typed := value.(type) {
	case json.Number:
		return typed.String()
	case map[string]any:
		for key, item := range typed {
			typed[key] = exactResponse(item)
		}
	case []any:
		for i, item := range typed {
			typed[i] = exactResponse(item)
		}
	}
	return value
}

func ledgerRPC(name string, payload map[string]any, read bool) (any, int) {
	role, base := "payment_app_rw", billingRWURL
	if read {
		role, base = "payment_app_ro", billingROURL
	}
	token, err := pgrstjwt.Sign(billingSecret, pgrstjwt.Claims{Role: role, Service: "payment", Issuer: "https://api.re8ch.com/payment", TenantID: tenantID, TTL: 2 * time.Minute})
	if err != nil {
		return nil, 503
	}
	encoded, _ := json.Marshal(payload)
	for attempt := 0; attempt < 3; attempt++ {
		request, _ := http.NewRequest("POST", base+"/rpc/"+name, bytes.NewReader(encoded))
		request.Header.Set("Authorization", "Bearer "+token)
		request.Header.Set("Content-Type", "application/json")
		request.Header.Set("Accept-Profile", "payment_api")
		request.Header.Set("Content-Profile", "payment_api")
		res, err := httpClient.Do(request)
		if err != nil {
			return nil, 503
		}
		raw, err := io.ReadAll(io.LimitReader(res.Body, 2<<20))
		_ = res.Body.Close()
		if err != nil {
			return nil, 503
		}
		if res.StatusCode >= 200 && res.StatusCode < 300 {
			var value any
			decoder := json.NewDecoder(bytes.NewReader(raw))
			decoder.UseNumber()
			if decoder.Decode(&value) != nil {
				return nil, 503
			}
			return exactResponse(value), 200
		}
		var failure struct {
			Code string `json:"code"`
		}
		_ = json.Unmarshal(raw, &failure)
		if failure.Code == "40001" && attempt < 2 {
			time.Sleep(time.Duration(attempt+1) * 20 * time.Millisecond)
			continue
		}
		switch failure.Code {
		case "42501":
			return nil, 403
		case "23505":
			return nil, 409
		case "P0002":
			return nil, 404
		case "P0001":
			return nil, 409
		case "22023", "23514", "23502", "22P02", "22003", "22007", "22008":
			return nil, 400
		}
		return nil, 503
	}
	return nil, 503
}

func nativeLedgerRoute(event nuclio.Event, method, path, origin string) nuclio.Response {
	op, id, ok := ledgerOperationFor(method, path)
	if !ok {
		methods := []string{}
		for _, candidate := range []string{"GET", "POST"} {
			if _, _, known := ledgerOperationFor(candidate, path); known {
				methods = append(methods, candidate)
			}
		}
		if len(methods) > 0 {
			r := response(405, map[string]any{"error": "method_not_allowed"}, origin)
			r.Headers["Allow"] = strings.Join(methods, ", ")
			return r
		}
		return response(404, map[string]any{"error": "not_found"}, origin)
	}
	identity, err := authenticate(event)
	if err != nil {
		return response(401, map[string]any{"error": "unauthorized"}, origin)
	}
	actor, err := creditsUser(identity.Subject)
	if err != nil {
		return response(401, map[string]any{"error": "unauthorized"}, origin)
	}
	args, ok := ledgerRequest(event.GetBody(), op.fields)
	if !ok {
		return response(400, map[string]any{"error": "invalid_request"}, origin)
	}
	tenants := billingTenants(identity, true)
	if op.read {
		tenants = billingTenants(identity, false)
	}
	if op.provider {
		tenants = billingServiceTenants(identity)
	}
	args["p_actor"], args["p_tenants"] = strings.ToLower(actor), tenants
	if op.rpc == "credit_journal_page" {
		parts := strings.Split(strings.Trim(path, "/"), "/")
		args["p_section"], args["p_before"] = parts[5], parts[6]
	}
	if op.rpc == "bifurcate_resource_quotas" {
		delete(args, "p_actor")
	}
	if op.pathArg != "" {
		if _, err := creditsUser(id); err != nil {
			return response(400, map[string]any{"error": "invalid_identifier"}, origin)
		}
		args[op.pathArg] = id
	}
	if op.rpc == "credit_wallet_ensure" && args["p_owner_kind"] == "personal" {
		if ref := args["p_owner_ref"]; ref != "" && ref != strings.ToLower(actor) {
			return response(403, map[string]any{"error": "owner_denied"}, origin)
		}
		args["p_owner_ref"] = strings.ToLower(actor)
	}
	switch op.rpc {
	case "credit_exchange_execute", "funds_pool_deposit", "funds_pool_withdraw", "bifurcate_quota_create", "bifurcate_measurement_refund":
		key := strings.TrimSpace(event.GetHeaderString("Idempotency-Key"))
		if len(key) < 8 || len(key) > 100 {
			return response(400, map[string]any{"error": "invalid_idempotency_key"}, origin)
		}
		args["p_key"] = key
	}
	out, status := ledgerRPC(op.rpc, args, op.read)
	if status != 200 {
		return response(status, map[string]any{"error": map[int]string{400: "invalid_request", 403: "forbidden", 404: "not_found", 409: "state_or_idempotency_conflict", 503: "ledger_unavailable"}[status]}, origin)
	}
	return response(op.status, out, origin)
}

// Collector authentication is distinct from a user's self-reported Measurement.
func nativeResourceObservation(event nuclio.Event, method, origin string) nuclio.Response {
	if method != "POST" {
		return response(405, map[string]any{"error": "method_not_allowed"}, origin)
	}
	provided := strings.TrimSpace(strings.TrimPrefix(event.GetHeaderString("Authorization"), "Bearer "))
	if !billingUsageAuthorized(provided) {
		return response(401, map[string]any{"error": "unauthorized"}, origin)
	}
	args, ok := ledgerRequest(event.GetBody(), map[string]string{"event_id": "text", "tenant": "optional", "resource": "text", "meter": "text", "unit": "text", "capacity": "quantity", "used": "quantity", "observed": "time", "evidence": "text"})
	if !ok {
		return response(400, map[string]any{"error": "invalid_observation"}, origin)
	}
	if args["p_tenant"] == "" {
		args["p_tenant"] = nil
	}
	args["p_source"] = "platform-bifurcate"
	out, status := ledgerRPC("bifurcate_resource_observe", args, false)
	if status != 200 {
		return response(status, map[string]any{"error": "observation_rejected"}, origin)
	}
	return response(201, out, origin)
}
