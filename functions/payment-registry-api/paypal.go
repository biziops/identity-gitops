package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

func paypalAccessToken() (string, error) {
	return paypalTokenForApp("")
}
func paypalTokenForApp(expected string) (string, error) {
	client, secret := paypalClientID, paypalSecret
	if expected != "" {
		client = env("SOFTWARE_PAYPAL_CLIENT_ID", "")
		secret = env("SOFTWARE_PAYPAL_CLIENT_SECRET", "")
	}
	if client == "" || secret == "" {
		return "", errors.New("PayPal is not configured")
	}
	req, _ := http.NewRequest(http.MethodPost, paypalURL+"/v1/oauth2/token", strings.NewReader("grant_type=client_credentials"))
	req.SetBasicAuth(client, secret)
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	res, err := httpClient.Do(req)
	if err != nil {
		return "", err
	}
	defer res.Body.Close()
	raw, _ := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if res.StatusCode < 200 || res.StatusCode >= 300 {
		return "", fmt.Errorf("PayPal OAuth status %d", res.StatusCode)
	}
	var result struct {
		AppID       string `json:"app_id"`
		AccessToken string `json:"access_token"`
	}
	if json.Unmarshal(raw, &result) != nil || result.AccessToken == "" || (expected != "" && result.AppID != expected) {
		return "", errors.New("invalid PayPal OAuth response")
	}
	return result.AccessToken, nil
}

func startPayPalOrder(paymentID string, in createInput, id identity, selectedTenant, idem string) (map[string]any, error) {
	token, err := paypalAccessToken()
	if err != nil {
		return nil, err
	}
	body := map[string]any{
		"intent": "CAPTURE",
		"purchase_units": []any{map[string]any{
			"reference_id": paymentID, "custom_id": paymentID, "invoice_id": in.BusinessReference,
			"description": "RE8CH software service fee",
			"amount":      map[string]any{"currency_code": "USD", "value": fmt.Sprintf("%d.%02d", in.AmountMinor/100, in.AmountMinor%100)},
		}},
		"payment_source": map[string]any{"paypal": map[string]any{"experience_context": map[string]any{
			"shipping_preference": "NO_SHIPPING", "user_action": "PAY_NOW",
			"return_url": "https://auth.re8ch.com/#billing/paypal-return",
			"cancel_url": "https://auth.re8ch.com/#billing/paypal-cancel",
		}}},
	}
	// Identity and tenancy are bound in pg-billing before this provider call;
	// PayPal receives only the immutable internal payment reference.
	_ = id
	_ = selectedTenant
	return paypalJSON(http.MethodPost, "/v2/checkout/orders", token, idem, body)
}

func paypalJSON(method, path, token, requestID string, body any) (map[string]any, error) {
	var reader io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			return nil, err
		}
		reader = bytes.NewReader(raw)
	}
	req, err := http.NewRequest(method, paypalURL+path, reader)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Prefer", "return=representation")
	if requestID != "" {
		req.Header.Set("PayPal-Request-Id", requestID)
	}
	res, err := httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	responseRaw, _ := io.ReadAll(io.LimitReader(res.Body, 2<<20))
	if res.StatusCode < 200 || res.StatusCode >= 300 {
		return nil, fmt.Errorf("PayPal status %d", res.StatusCode)
	}
	var out map[string]any
	if json.Unmarshal(responseRaw, &out) != nil {
		return nil, errors.New("invalid PayPal response")
	}
	return out, nil
}

func paypalApprovalURL(order map[string]any) string {
	links, _ := order["links"].([]any)
	for _, item := range links {
		link := object(item)
		if text(link["rel"]) == "payer-action" || text(link["rel"]) == "approve" {
			return text(link["href"])
		}
	}
	return ""
}

func validPayPalApprovalURL(raw string) bool {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.User != nil || u.Fragment != "" {
		return false
	}
	return u.Hostname() == "www.paypal.com" || u.Hostname() == "www.sandbox.paypal.com"
}

func paypalWebhookHandler(event nuclio.Event) nuclio.Response {
	if paypalClientID == "" || paypalSecret == "" || paypalWebhook == "" {
		return response(503, map[string]any{"error": "provider_webhook_not_configured"}, "")
	}
	raw := event.GetBody()
	var envelope map[string]any
	if json.Unmarshal(raw, &envelope) != nil {
		return response(400, map[string]any{"error": "invalid_json"}, "")
	}
	verified, err := verifyPayPalWebhook(event, envelope)
	if err != nil {
		return response(503, map[string]any{"error": "provider_verification_unavailable"}, "")
	}
	if !verified {
		return response(401, map[string]any{"error": "invalid_signature"}, "")
	}
	eventID, eventType := text(envelope["id"]), strings.ToUpper(text(envelope["event_type"]))
	resource := object(envelope["resource"])
	orderID := paypalOrderID(resource)
	if eventID == "" || orderID == "" {
		return response(400, map[string]any{"error": "invalid_webhook_content"}, "")
	}
	if eventType == "CHECKOUT.ORDER.APPROVED" {
		capture, captureErr := capturePayPalOrder(orderID, eventID+":capture")
		if captureErr != nil {
			return response(503, map[string]any{"error": "provider_capture_unavailable"}, "")
		}
		resource, eventType = paypalCaptureResult(orderID, capture)
		if eventType == "" {
			return response(503, map[string]any{"error": "provider_capture_unconfirmed"}, "")
		}
	}
	status := paypalEventStatus(eventType)
	if status == "" {
		return response(200, map[string]any{"received": true}, "")
	}
	amountMinor, currency, amountErr := paypalAmount(resource)
	if amountErr != nil {
		return response(400, map[string]any{"error": "invalid_webhook_amount"}, "")
	}
	if eventType == "PAYMENT.CAPTURE.REFUNDED" {
		_, err = rpc(rwURL, "refund_apply_provider_webhook", map[string]any{
			"p_provider": "paypal", "p_provider_id": orderID, "p_refund_ref": text(resource["id"]),
			"p_source_event_id": eventID, "p_amount_minor": amountMinor, "p_currency": currency,
			"p_raw_hash_hex": shaHex(raw), "p_signature_verified": true,
		})
	} else {
		_, err = rpc(rwURL, "payment_apply_provider_webhook", map[string]any{
			"p_provider": "paypal", "p_provider_id": orderID, "p_source_event_id": eventID,
			"p_status": status, "p_event_type": eventType, "p_occurred_at": text(envelope["create_time"]),
			"p_amount_minor": amountMinor, "p_currency": currency,
			"p_normalized_payload": map[string]any{"provider_order_id": orderID, "status": status, "amount_minor": amountMinor, "currency": currency},
			"p_raw_hash_hex":       shaHex(raw), "p_signature_verified": true,
		})
	}
	if err != nil {
		return registryError("")
	}
	return response(200, map[string]any{"received": true}, "")
}

func verifyPayPalWebhook(event nuclio.Event, envelope map[string]any) (bool, error) {
	token, err := paypalAccessToken()
	if err != nil {
		return false, err
	}
	return verifyPayPalDestination(event, envelope, paypalWebhook, token)
}

func verifyPayPalDestination(event nuclio.Event, envelope map[string]any, webhookID, token string) (bool, error) {
	body := map[string]any{
		"auth_algo":         event.GetHeaderString("PayPal-Auth-Algo"),
		"cert_url":          event.GetHeaderString("PayPal-Cert-Url"),
		"transmission_id":   event.GetHeaderString("PayPal-Transmission-Id"),
		"transmission_sig":  event.GetHeaderString("PayPal-Transmission-Sig"),
		"transmission_time": event.GetHeaderString("PayPal-Transmission-Time"),
		"webhook_id":        webhookID, "webhook_event": envelope,
	}
	result, err := paypalJSON(http.MethodPost, "/v1/notifications/verify-webhook-signature", token, "", body)
	return err == nil && text(result["verification_status"]) == "SUCCESS", err
}

func capturePayPalOrder(orderID, requestID string) (map[string]any, error) {
	token, err := paypalAccessToken()
	if err != nil {
		return nil, err
	}
	return paypalJSON(http.MethodPost, "/v2/checkout/orders/"+url.PathEscape(orderID)+"/capture", token, requestID, map[string]any{})
}

// Software fees create exactly one purchase unit with one full capture.
func paypalCaptureResult(orderID string, order map[string]any) (map[string]any, string) {
	units, _ := order["purchase_units"].([]any)
	if orderID == "" || text(order["id"]) != orderID || len(units) != 1 {
		return nil, ""
	}
	payments := object(object(units[0])["payments"])
	captures, _ := payments["captures"].([]any)
	if len(captures) != 1 {
		return nil, ""
	}
	capture := object(captures[0])
	if text(capture["id"]) == "" {
		return nil, ""
	}
	switch text(capture["status"]) {
	case "COMPLETED":
		return capture, "PAYMENT.CAPTURE.COMPLETED"
	case "PENDING":
		return capture, "PAYMENT.CAPTURE.PENDING"
	case "DECLINED", "FAILED":
		return capture, "PAYMENT.CAPTURE.DENIED"
	default:
		return nil, ""
	}
}

func paypalOrderID(resource map[string]any) string {
	supplementary := object(resource["supplementary_data"])
	if orderID := text(object(supplementary["related_ids"])["order_id"]); orderID != "" {
		return orderID
	}
	// CHECKOUT.ORDER.APPROVED resources are orders and contain purchase_units.
	if _, ok := resource["purchase_units"]; ok {
		return text(resource["id"])
	}
	return ""
}

func paypalEventStatus(eventType string) string {
	switch eventType {
	case "PAYMENT.CAPTURE.COMPLETED":
		return "succeeded"
	case "PAYMENT.CAPTURE.PENDING":
		return "processing"
	case "PAYMENT.CAPTURE.DENIED", "CHECKOUT.ORDER.VOIDED":
		return "failed"
	case "PAYMENT.CAPTURE.REFUNDED":
		return "refunded"
	default:
		return ""
	}
}

func paypalAmount(resource map[string]any) (int64, string, error) {
	amount := object(resource["amount"])
	value, currency := text(amount["value"]), strings.ToUpper(text(amount["currency_code"]))
	parts := strings.Split(value, ".")
	if currency == "" || len(parts) > 2 || len(parts[0]) == 0 {
		return 0, "", errors.New("invalid amount")
	}
	fraction := ""
	if len(parts) == 2 {
		fraction = parts[1]
	}
	if len(fraction) > 2 {
		return 0, "", errors.New("invalid amount precision")
	}
	for len(fraction) < 2 {
		fraction += "0"
	}
	whole, err1 := strconv.ParseInt(parts[0], 10, 64)
	cents, err2 := strconv.ParseInt(fraction, 10, 64)
	if err1 != nil || err2 != nil || whole < 0 || cents < 0 {
		return 0, "", errors.New("invalid amount")
	}
	return whole*100 + cents, currency, nil
}
