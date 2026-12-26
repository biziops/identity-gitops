package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"regexp"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

// The adapter has no billing RPC or signing credentials. Only the customer
// sandbox may verify receipts and post test credits.
const nileToken = "41eca9bc828a3005b9a3b909f2cc5c2a54794de05f"
const nileBase = "https://nile-api.payments.svc.cluster.local:8080/commerce/v1/crypto/"

var nileID = regexp.MustCompile("^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$")
var nileHash = regexp.MustCompile("^[a-f0-9]{64}$")
var nileAddress = regexp.MustCompile("^41[a-f0-9]{40}$")
var nileKey = regexp.MustCompile("^[A-Za-z0-9_-]{8,100}$")
var nileCheckoutPath = "/run/nile-checkout/index.html"
var nileClient = &http.Client{Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}

type nileBinding struct{ tenant, payer, sender, receiver string }

func (b nileBinding) valid() bool {
	validWallet := func(addr string) bool {
		return nileAddress.MatchString(addr) && addr != nileToken && addr != "41"+strings.Repeat("0", 40)
	}
	return b.tenant != "" && b.tenant != "admin" && nileID.MatchString(b.payer) &&
		validWallet(b.sender) && validWallet(b.receiver) && b.sender != b.receiver
}

type nileOrder struct {
	ID        string     `json:"id"`
	Order     string     `json:"order_id"`
	Actor     string     `json:"requested_by"`
	Token     string     `json:"token"`
	Sender    string     `json:"sender"`
	Recipient string     `json:"recipient"`
	Units     string     `json:"units"`
	Expires   time.Time  `json:"expires_at"`
	Tx        *string    `json:"txid"`
	Confirmed *time.Time `json:"block_time"`
	State     string     `json:"state"`
}

func (o nileOrder) matches(b nileBinding, id string) bool {
	if !nileID.MatchString(o.ID) || !nileID.MatchString(o.Order) || (id != "" && id != o.ID) ||
		o.Actor != b.payer || o.Token != nileToken || o.Sender != b.sender || o.Recipient != b.receiver ||
		o.Units != "1000000" || o.Expires.IsZero() || o.Tx != nil && !nileHash.MatchString(*o.Tx) {
		return false
	}
	switch o.State {
	case "requested", "expired":
		return o.Confirmed == nil
	case "review":
		return o.Tx != nil && o.Confirmed == nil
	case "confirmed":
		return o.Tx != nil && o.Confirmed != nil && !o.Confirmed.IsZero() && o.Confirmed.Before(o.Expires)
	}
	return false
}

// The reviewed customer checkout is mounted separately. Never serve unsigned
// HTML from a network response on the authenticated Commerce origin.
func nileCheckout(origin string) nuclio.Response {
	digest := os.Getenv("COMMERCE_NILE_CHECKOUT_SHA256")
	page, err := os.ReadFile(nileCheckoutPath)
	return checkedCheckout(page, digest, err, origin)
}
func checkedCheckout(page []byte, digest string, err error, origin string) nuclio.Response {
	sum := sha256.Sum256(page)
	if err != nil || len(page) == 0 || len(page) > 256<<10 || hex.EncodeToString(sum[:]) != digest {
		return response(503, map[string]string{"error": "checkout_unavailable"}, origin)
	}
	policy := "default-src 'none'; img-src data:; connect-src 'self'; form-action 'none'; base-uri 'none'; frame-ancestors 'none'"
	for _, tag := range []string{"script", "style"} {
		_, rest, found := bytes.Cut(page, []byte("<"+tag+">"))
		inline, _, closed := bytes.Cut(rest, []byte("</"+tag+">"))
		if !found || !closed {
			return response(503, map[string]string{"error": "checkout_unavailable"}, origin)
		}
		hash := sha256.Sum256(inline)
		policy += "; " + tag + "-src 'sha256-" + base64.StdEncoding.EncodeToString(hash[:]) + "'"
	}
	return nuclio.Response{StatusCode: 200, ContentType: "text/html; charset=utf-8", Body: page, Headers: map[string]any{
		"Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
		"Content-Security-Policy": policy,
	}}
}

func nileTopup(event nuclio.Event, method, path, origin string) nuclio.Response {
	fail := func(status int, msg string) nuclio.Response {
		return response(status, map[string]string{"error": msg}, origin)
	}
	b := nileBinding{os.Getenv("COMMERCE_NILE_TENANT"), os.Getenv("COMMERCE_NILE_PAYER_UUID"), os.Getenv("COMMERCE_NILE_SENDER"), os.Getenv("COMMERCE_NILE_RECEIVER")}
	if os.Getenv("COMMERCE_NILE_SANDBOX") != "true" {
		return fail(404, "channel_disabled")
	}
	if !b.valid() {
		return fail(503, "channel_unavailable")
	}
	if path == "checkout" && method == "GET" {
		return nileCheckout(origin)
	}
	parts := strings.Split(path, "/")
	id := ""
	if len(parts) > 1 {
		id = parts[1]
	}
	create := path == "orders" && method == "POST"
	receipt := len(parts) == 3 && parts[0] == "orders" && nileID.MatchString(id) && parts[2] == "receipts" && method == "POST"
	status := len(parts) == 2 && parts[0] == "orders" && nileID.MatchString(id) && method == "GET"
	channels := path == "channels" && method == "GET"
	if !create && !receipt && !status && !channels {
		return fail(404, "not_found")
	}
	bearer := event.GetHeaderString("Authorization")
	if !strings.HasPrefix(bearer, "Bearer ") {
		return fail(401, "bearer_required")
	}
	actor, err := authenticateHeaders(bearer, "")
	if err != nil {
		return fail(401, "unauthorized")
	}
	if actor.Subject != b.payer {
		return fail(403, "payer_denied")
	}
	tenant, err := activeTenantHeaders(bearer, "", actor.Subject)
	if err != nil || tenant != b.tenant {
		return fail(403, "tenant_denied")
	}
	if channels {
		return response(200, map[string]any{"items": []any{map[string]any{"channel": "usdt_tron_nile", "sandbox": true, "token": nileToken, "units": "1000000", "decimals": 6, "test_credits": 100, "checkout": "/commerce/v1/crypto/checkout"}}}, origin)
	}
	body := event.GetBody()
	if len(body) > 4096 {
		return fail(413, "invalid_body")
	}
	key := event.GetHeaderString("Idempotency-Key")
	var in struct {
		Tx    string `json:"txid"`
		Index *int32 `json:"index"`
	}
	if create {
		if !nileKey.MatchString(key) {
			return fail(400, "invalid_idempotency_key")
		}
		var fields map[string]any
		if len(body) > 0 && (json.Unmarshal(body, &fields) != nil || fields == nil || len(fields) != 0) {
			return fail(400, "fixed_quote_required")
		}
		body = []byte("{}")
	} else if receipt {
		d := json.NewDecoder(bytes.NewReader(body))
		d.DisallowUnknownFields()
		if d.Decode(&in) != nil || d.Decode(new(any)) != io.EOF || !nileHash.MatchString(in.Tx) || in.Index == nil || *in.Index < 0 {
			return fail(400, "invalid_receipt")
		}
		body, _ = json.Marshal(in)
	} else {
		body = nil
	}
	req, err := http.NewRequest(method, nileBase+path, bytes.NewReader(body))
	if err != nil {
		return fail(503, "channel_unavailable")
	}
	req.Header.Set("Authorization", bearer)
	if method == "POST" {
		req.Header.Set("Content-Type", "application/json")
	}
	if create {
		req.Header.Set("Idempotency-Key", key)
	}
	res, err := nileClient.Do(req)
	if err != nil {
		return fail(503, "channel_unavailable")
	}
	defer res.Body.Close()
	switch res.StatusCode {
	case 200:
	case 400, 401, 403, 404, 409, 413:
		return fail(res.StatusCode, "topup_rejected")
	default:
		return fail(503, "channel_unavailable")
	}
	raw, err := io.ReadAll(io.LimitReader(res.Body, 16385))
	var order nileOrder
	if err != nil || len(raw) > 16384 || json.Unmarshal(raw, &order) != nil || !order.matches(b, id) || receipt && (order.Tx == nil || *order.Tx != in.Tx) {
		return fail(502, "invalid_topup_response")
	}
	return response(200, order, origin)
}
