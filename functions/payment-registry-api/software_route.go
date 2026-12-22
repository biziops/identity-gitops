package main

import (
	"bytes"
	"encoding/json"
	"errors"
	nuclio "github.com/nuclio/nuclio-sdk-go"
	"io"
	"regexp"
	"strconv"
	"strings"
)

var unavailableBill = errors.New("unavailable software bill")

type sandboxRegistry struct{ merchant, provider string }

func (r sandboxRegistry) params(tenant, payer, id string) map[string]any {
	return map[string]any{"p_tenant": tenant, "p_payer": payer, "p_id": id, "p_merchant": r.merchant, "p_provider": r.provider}
}

func (r sandboxRegistry) Reserve(tenant, payer, id string) (softwareBill, checkoutApproval, error) {
	v, err := rpc(rwURL, "software_sandbox_reserve", r.params(tenant, payer, id))
	if err != nil {
		return softwareBill{}, checkoutApproval{}, err
	}
	if text(v["id"]) == "" {
		return softwareBill{}, checkoutApproval{}, unavailableBill
	}
	amount, err := strconv.ParseInt(text(v["amount_minor"]), 10, 64)
	if err != nil {
		return softwareBill{}, checkoutApproval{}, invalidBill
	}
	bill := softwareBill{
		Tenant: text(v["tenant"]), Payer: text(v["payer"]), Merchant: text(v["merchant"]),
		ID: text(v["id"]), Revision: text(v["revision"]), Provider: text(v["provider"]),
		Mode: text(v["mode"]), AmountUSDMinor: amount, Plan: text(v["plan"]),
		Period: text(v["period"]), Closeout: text(v["closeout"]),
	}
	return bill, checkoutApproval{text(v["provider_id"]), text(v["approval_url"])}, nil
}

func (r sandboxRegistry) SaveApproval(b softwareBill, a checkoutApproval) error {
	params := r.params(b.Tenant, b.Payer, b.ID)
	params["p_revision"] = b.Revision
	params["p_provider_id"] = a.ProviderID
	params["p_approval_url"] = a.URL
	v, err := rpc(rwURL, "software_sandbox_save", params)
	if err != nil {
		return err
	}
	if v["saved"] != true {
		return unavailableBill
	}
	return nil
}

func softwareSandboxRoute(event nuclio.Event, tenant, payer, origin string) nuclio.Response {
	fail := func(status int, reason string) nuclio.Response {
		return response(status, map[string]any{"error": reason}, origin)
	}
	if env("SOFTWARE_SANDBOX_CHECKOUT", "") != "enabled" {
		return fail(404, "not_found")
	}
	if !strings.HasPrefix(event.GetHeaderString("Authorization"), "Bearer ") {
		return fail(401, "bearer_required")
	}
	var in struct {
		ID       string `json:"obligation_id"`
		Provider string `json:"provider"`
	}
	if !decodeSoftwareRequest(event.GetBody(), &in) || !softwareID.MatchString(in.ID) || (in.Provider != "paypal" && in.Provider != "stripe") {
		return fail(400, "invalid_checkout")
	}
	merchant := softwareMerchant{
		ID: env("SOFTWARE_SANDBOX_MERCHANT", ""), Provider: in.Provider,
		Sandbox: true, StripeKey: env("STRIPE_SANDBOX_RESTRICTED_KEY", ""),
	}
	if merchant.ID == "" || (in.Provider == "paypal" && (paypalURL != "https://api-m.sandbox.paypal.com" || paypalClientID == "" || paypalSecret == "")) || (in.Provider == "stripe" && !strings.HasPrefix(merchant.StripeKey, "rk_test_")) {
		return fail(503, "sandbox_not_configured")
	}
	a, err := merchant.checkout(sandboxRegistry{merchant.ID, in.Provider}, tenant, payer, in.ID)
	if errors.Is(err, unavailableBill) {
		return fail(404, "not_found")
	}
	if err != nil {
		return fail(502, "checkout_unavailable")
	}
	return response(200, map[string]any{"environment": "sandbox", "status": "approval_required", "approval_url": a.URL, "provider_id": a.ProviderID}, origin)
}

var softwareID = regexp.MustCompile("^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$")

func decodeSoftwareRequest(raw []byte, dst any) bool {
	d := json.NewDecoder(bytes.NewReader(raw))
	d.DisallowUnknownFields()
	return d.Decode(dst) == nil && d.Decode(new(any)) == io.EOF
}
