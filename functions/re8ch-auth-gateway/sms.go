package main

import (
	"crypto/hmac"
	"crypto/sha1"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/url"
	"sort"
	"strings"
	"time"
)

func normalizePhone(raw string) (string, error) {
	value := strings.Map(func(r rune) rune {
		if r == ' ' || r == '-' || r == '(' || r == ')' {
			return -1
		}
		return r
	}, strings.TrimSpace(raw))
	if len(value) == 11 && strings.HasPrefix(value, "1") {
		value = "+86" + value // Existing mainland callers remain compatible.
	}
	if strings.HasPrefix(value, "00") {
		value = "+" + value[2:]
	}
	if len(value) < 9 || len(value) > 16 || value[0] != '+' || value[1] < '1' || value[1] > '9' {
		return "", fmt.Errorf("手机号必须使用 E.164 国际格式")
	}
	for _, digit := range value[1:] {
		if digit < '0' || digit > '9' {
			return "", fmt.Errorf("手机号必须使用 E.164 国际格式")
		}
	}
	return value, nil
}

func phoneIdentityTarget(phone string) string {
	return "phone:" + phone
}

func phoneSyntheticEmail(phone string) string {
	digits := strings.TrimPrefix(phone, "+")
	return "phone-" + digits + "@phone.re8ch.local"
}

func phoneDisplayName(phone string) string {
	digits := strings.TrimPrefix(phone, "+")
	if len(digits) >= 4 {
		return "手机用户" + digits[len(digits)-4:]
	}
	return "手机用户"
}

func maskPhone(phone string) string {
	digits := strings.TrimPrefix(phone, "+")
	if len(digits) < 7 {
		return "+****"
	}
	return "+" + digits[:3] + "****" + digits[len(digits)-4:]
}

func phoneOTPDeliveryMode() string {
	mode := strings.ToLower(strings.TrimSpace(phoneSMSDelivery))
	if mode != "" {
		return mode
	}
	if aliyunSMSAccessKey != "" && aliyunSMSSecret != "" && aliyunSMSSignName != "" && aliyunSMSTemplate != "" {
		return "aliyun"
	}
	return "log"
}

func sendPhoneOTP(phone, code, service string) error {
	switch phoneOTPDeliveryMode() {
	case "aliyun", "sms":
		return sendAliyunSMSCode(phone, code, service)
	case "mock", "log":
		return nil
	default:
		return fmt.Errorf("unsupported phone sms delivery mode %q", phoneSMSDelivery)
	}
}

func aliyunPercent(s string) string {
	return strings.ReplaceAll(url.QueryEscape(s), "+", "%20")
}

func aliyunCanonical(params map[string]string) string {
	keys := make([]string, 0, len(params))
	for k := range params {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	parts := make([]string, 0, len(keys))
	for _, k := range keys {
		parts = append(parts, aliyunPercent(k)+"="+aliyunPercent(params[k]))
	}
	return strings.Join(parts, "&")
}

func sendAliyunSMSCode(phone, code, _ string) error {
	digits := strings.TrimPrefix(phone, "+")
	signName, templateCode := aliyunSMSSignName, aliyunSMSTemplate
	if !strings.HasPrefix(phone, "+86") {
		signName = env("ALIYUN_SMS_SIGN_NAME_INTL", "")
		templateCode = env("ALIYUN_SMS_TEMPLATE_CODE_INTL", "")
	}
	if aliyunSMSAccessKey == "" || aliyunSMSSecret == "" || signName == "" || templateCode == "" {
		if aliyunSMSMock || strings.ToLower(strings.TrimSpace(env("NODE_ENV", ""))) != "prod" {
			return nil
		}
		return fmt.Errorf("SMS provider signature and template are not configured")
	}
	templateParam, _ := json.Marshal(map[string]any{"code": code})
	params := map[string]string{
		"Action":           "SendSms",
		"Version":          "2017-05-25",
		"Format":           "JSON",
		"AccessKeyId":      aliyunSMSAccessKey,
		"SignatureMethod":  "HMAC-SHA1",
		"SignatureNonce":   randomToken(18),
		"SignatureVersion": "1.0",
		"Timestamp":        time.Now().UTC().Format("2006-01-02T15:04:05Z"),
		"RegionId":         aliyunSMSRegion,
		"PhoneNumbers":     digits,
		"SignName":         signName,
		"TemplateCode":     templateCode,
		"TemplateParam":    string(templateParam),
	}
	canonical := aliyunCanonical(params)
	mac := hmac.New(sha1.New, []byte(aliyunSMSSecret+"&"))
	mac.Write([]byte("GET&" + aliyunPercent("/") + "&" + aliyunPercent(canonical)))
	endpoint := strings.Trim(strings.TrimPrefix(strings.TrimPrefix(aliyunSMSEndpoint, "https://"), "http://"), "/")
	reqURL := "https://" + endpoint + "/?" + canonical + "&Signature=" + aliyunPercent(base64.StdEncoding.EncodeToString(mac.Sum(nil)))
	res, err := httpClient.Get(reqURL)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	raw, _ := io.ReadAll(res.Body)
	var out map[string]any
	_ = json.Unmarshal(raw, &out)
	if res.StatusCode >= 300 || asString(out["Code"]) != "OK" {
		msg := asString(out["Message"])
		if msg == "" {
			msg = string(raw)
		}
		code := asString(out["Code"])
		if code == "" {
			code = "SMS_FAILED"
		}
		return fmt.Errorf("%s: %s", code, msg)
	}
	return nil
}
