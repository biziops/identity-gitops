// Command siren-provider-check only reads live catalog and API capabilities.
// The sole output file is a sealed GitHub Environment secret, never an OAuth token.
package main

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"regexp"
	"strings"
	"time"

	"golang.org/x/crypto/nacl/box"
)

const environmentKey = "TaUnqzwAY5I4bDP56Mn0KcXQBWcU1ZcBmcvUffpVdC0="
const plan = "P-13532321JF201520ENMVQ4GQ"
const product = "PROD-6XB645962B158553X"
const paypal = "https://api-m.paypal.com"

var client = &http.Client{Timeout: 15 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}

func call(req *http.Request, out any) bool {
	resp, err := client.Do(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		fmt.Println("HTTP status", resp.StatusCode)
		return false
	}
	return json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(out) == nil
}

func stripeRead(path string) bool {
	key := os.Getenv("STRIPE_KEY")
	if !strings.HasPrefix(key, "rk_live_") {
		return false
	}
	req, _ := http.NewRequest("GET", "https://api.stripe.com/v1/"+path+"?limit=1", nil)
	req.SetBasicAuth(key, "")
	var result struct{ Object string }
	return call(req, &result) && result.Object == "list"
}

func seal(id string, key string) ([]byte, error) {
	raw, err := base64.StdEncoding.DecodeString(key)
	if err != nil || len(raw) != 32 || !regexp.MustCompile("^APP-[A-Za-z0-9-]{5,90}$").MatchString(id) {
		return nil, fmt.Errorf("invalid binding")
	}
	sealed, err := box.SealAnonymous(nil, []byte(id), (*[32]byte)(raw), rand.Reader)
	if err != nil {
		return nil, err
	}
	return json.Marshal(map[string]string{"key_id": "3380204578043523366", "encrypted_value": base64.StdEncoding.EncodeToString(sealed)})
}

var monthlyUSD = regexp.MustCompile(`^9([.]0{1,2})?$`)

func paypalRead() bool {
	id, secret := os.Getenv("PP_CLIENT"), os.Getenv("PP_SECRET")
	if id == "" || secret == "" {
		return false
	}
	req, _ := http.NewRequest("POST", paypal+"/v1/oauth2/token", strings.NewReader("grant_type=client_credentials"))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.SetBasicAuth(id, secret)
	var oauth struct {
		Token string `json:"access_token"`
		App   string `json:"app_id"`
	}
	if !call(req, &oauth) || oauth.Token == "" {
		return false
	}
	fmt.Println("PayPal OAuth accepted")
	req, _ = http.NewRequest("GET", paypal+"/v1/billing/plans/"+plan, nil)
	req.Header.Set("Authorization", "Bearer "+oauth.Token)
	var p struct {
		ID, Status string
		Quantity   *bool `json:"quantity_supported"`
		Prefs      struct {
			Auto    *bool `json:"auto_bill_outstanding"`
			Failure int   `json:"payment_failure_threshold"`
			Fee     *struct {
				Currency string `json:"currency_code"`
				Value    string
			} `json:"setup_fee"`
		} `json:"payment_preferences"`
		Taxes   *struct{ Percentage string } `json:"taxes"`
		Product string                       `json:"product_id"`
		Cycles  []struct {
			Tenure    string `json:"tenure_type"`
			Total     *int   `json:"total_cycles"`
			Frequency struct {
				Unit  string `json:"interval_unit"`
				Count int    `json:"interval_count"`
			}
			Pricing struct {
				Tiers any `json:"tiers"`
				Price struct {
					Currency string `json:"currency_code"`
					Value    string
				} `json:"fixed_price"`
			} `json:"pricing_scheme"`
		} `json:"billing_cycles"`
	}
	if !call(req, &p) {
		fmt.Println("PayPal plan read failed")
		return false
	}
	if len(p.Cycles) != 1 {
		fmt.Println("unexpected cycle count")
		return false
	}
	c := p.Cycles[0]
	zero := regexp.MustCompile(`^0([.]0{1,2})?$`)
	fee := p.Prefs.Fee
	checks := map[string]bool{
		"plan": p.ID == plan, "product": p.Product == product, "active": p.Status == "ACTIVE",
		"fixed":   p.Quantity != nil && !*p.Quantity && c.Pricing.Tiers == nil,
		"monthly": c.Frequency.Unit == "MONTH" && c.Frequency.Count == 1,
		"regular": c.Tenure == "REGULAR", "unlimited": c.Total != nil && *c.Total == 0,
		"currency": c.Pricing.Price.Currency == "USD", "amount": monthlyUSD.MatchString(c.Pricing.Price.Value),
		"outstanding": p.Prefs.Auto != nil && !*p.Prefs.Auto, "threshold": p.Prefs.Failure == 1,
		"setup": fee == nil || (zero.MatchString(fee.Value) && fee.Currency == "USD"),
		"tax":   p.Taxes == nil || zero.MatchString(p.Taxes.Percentage),
	}
	ok := true
	for field, valid := range checks {
		if !valid {
			fmt.Println("mismatch", field)
			ok = false
		}
	}
	if !ok {
		return false
	}
	fmt.Println("PayPal active product and monthly terms matched")
	if bound := os.Getenv("PP_APP"); bound != "" {
		return oauth.App == bound && verifyRoutes(oauth.Token)
	}
	data, err := seal(oauth.App, environmentKey)
	return err == nil && os.WriteFile("app.sealed.json", data, 0600) == nil
}
func main() {
	if want := os.Getenv("RECEIPT_MATCH"); want != "" {
		ok := verifyReceipt(want)
		fmt.Println("Stripe live session and paid invoice match", ok)
		if !ok {
			os.Exit(1)
		}
		return
	}
	ok := true
	for _, path := range []string{"checkout/sessions", "invoices"} {
		result := stripeRead(path)
		fmt.Println("Stripe read", path, result)
		ok = ok && result
	}
	result := paypalRead()
	fmt.Println("PayPal app and callback binding", result)
	if !ok || !result {
		os.Exit(1)
	}
}
