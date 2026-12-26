package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"strconv"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
	"re8ch/pkg/wechatpayx"
)

func nativeWechatConfig() wechatpayx.Config {
	return wechatpayx.Config{
		Enabled: true,
		MchID:   env("WX_PAY_MCH_ID", ""), AppID: env("WX_PAY_APP_ID", ""),
		SerialNo: env("WX_PAY_SERIAL_NO", ""), PrivateKey: env("WX_PAY_PRIVATE_KEY", ""),
		APIV3Key: env("WX_PAY_API_V3_KEY", ""), PlatformPublicKey: env("WX_PAY_PLATFORM_PUBLIC_KEY", ""),
		PlatformSerialNo: env("WX_PAY_PLATFORM_SERIAL_NO", ""),
		Gateway:          "https://api.mch.weixin.qq.com",
		NotifyURL:        "https://api.re8ch.com/payment/v1/webhooks/wechat",
	}
}

func nativeWechatTopup(orderID, origin string) nuclio.Response {
	cfg := nativeWechatConfig()
	if cfg.MchID == "" || cfg.AppID == "" {
		return response(503, map[string]any{"error": "wechat_unavailable"}, origin)
	}
	out, err := billingWriteRPC("billing_native_topup_start", map[string]any{
		"p_topup": orderID, "p_merchant_id": cfg.MchID})
	if err != nil {
		return registryError(origin)
	}
	amount, ok := out["amountMinor"].(float64)
	if !ok || amount <= 0 || amount > 2147483647 || amount != float64(int64(amount)) ||
		text(out["currency"]) != "CNY" {
		return response(503, map[string]any{"error": "invalid_topup_amount"}, origin)
	}
	action := object(out["client_action"])
	if text(action["code_url"]) != "" {
		return response(200, map[string]any{"order": out, "client_action": action}, origin)
	}
	if text(out["status"]) == "succeeded" {
		return response(200, map[string]any{"order": out, "client_action": action}, origin)
	}
	expires, err := time.Parse(time.RFC3339Nano, text(out["expiresAt"]))
	if err != nil || time.Now().After(expires) {
		return response(409, map[string]any{"error": "topup_expired", "orderId": orderID}, origin)
	}
	created, err := wechatpayx.CreateNativeOrder(httpClient, cfg, wechatpayx.NativeOrderRequest{
		OutTradeNo: text(out["outTradeNo"]), Description: "RE8CH Credits",
		AmountFen: int(amount), Attach: orderID, ExpiresAt: expires})
	if err != nil {
		if strings.HasPrefix(err.Error(), "NO_AUTH:") {
			return response(503, map[string]any{"error": "wechat_merchant_restricted", "orderId": orderID}, origin)
		}
		return response(502, map[string]any{"error": "wechat_order_unknown", "orderId": orderID}, origin)
	}
	bound, err := billingWriteRPC("billing_native_topup_bind", map[string]any{
		"p_topup": orderID, "p_code_url": created.CodeURL})
	if err != nil {
		return response(503, map[string]any{"error": "topup_persist_failed", "orderId": orderID}, origin)
	}
	return response(201, map[string]any{"order": bound, "client_action": object(bound["client_action"])}, origin)
}

func nativeWechatWebhook(event nuclio.Event) nuclio.Response {
	cfg := nativeWechatConfig()
	raw := event.GetBody()
	headers := map[string]string{}
	for _, name := range []string{"Wechatpay-Timestamp", "Wechatpay-Nonce", "Wechatpay-Signature", "Wechatpay-Serial"} {
		headers[name] = event.GetHeaderString(name)
	}
	stamp, err := strconv.ParseInt(headers["Wechatpay-Timestamp"], 10, 64)
	if err != nil || time.Since(time.Unix(stamp, 0)) > 5*time.Minute ||
		time.Until(time.Unix(stamp, 0)) > 5*time.Minute || headers["Wechatpay-Serial"] == "" ||
		!wechatpayx.VerifyNotifySignature(cfg, headers, raw) {
		return response(401, map[string]any{"code": "FAIL", "message": "signature"}, "")
	}
	var body wechatpayx.NotifyBody
	if json.Unmarshal(raw, &body) != nil || body.ID == "" {
		return response(400, map[string]any{"code": "FAIL", "message": "body"}, "")
	}
	data, err := wechatpayx.DecryptResource(cfg, body.Resource)
	if err != nil {
		return response(500, map[string]any{"code": "FAIL", "message": "decrypt"}, "")
	}
	amount, _ := data["amount"].(map[string]any)
	total, _ := amount["total"].(float64)
	state := text(data["trade_state"])
	if text(data["mchid"]) != cfg.MchID || text(data["appid"]) != cfg.AppID ||
		text(amount["currency"]) != "CNY" || total <= 0 || total > 2147483647 ||
		text(data["out_trade_no"]) == "" || !strings.HasPrefix(text(data["out_trade_no"]), "BT") ||
		text(data["attach"]) == "" ||
		(state == "SUCCESS" && (body.EventType != "TRANSACTION.SUCCESS" || text(data["transaction_id"]) == "")) {
		return response(400, map[string]any{"code": "FAIL", "message": "mismatch"}, "")
	}
	hash := sha256.Sum256(raw)
	_, err = billingWriteRPC("billing_native_topup_apply", map[string]any{
		"p_event_id": body.ID, "p_event_type": body.EventType, "p_merchant_id": cfg.MchID,
		"p_out_trade_no": data["out_trade_no"], "p_attach": data["attach"],
		"p_transaction_id": data["transaction_id"], "p_trade_state": state,
		"p_amount_minor": int64(total), "p_currency": "CNY",
		"p_raw_sha256": hex.EncodeToString(hash[:]), "p_signature_verified": true})
	if err != nil {
		return response(500, map[string]any{"code": "FAIL", "message": "persist"}, "")
	}
	return response(200, map[string]any{"code": "SUCCESS", "message": "成功"}, "")
}
