package main

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strconv"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

var identitySMSHookSecret = env("IDENTITY_SEND_SMS_HOOK_SECRET", "")

func v2SendSMSHook(event nuclio.Event) nuclio.Response {
	if err := verifyStandardIdentityHook(event, identitySMSHookSecret); err != nil {
		return errorResp(401, "invalid_hook", "SMS hook signature invalid", "")
	}
	var payload struct {
		User struct {
			Phone       string `json:"phone"`
			PhoneChange string `json:"phone_change"`
		} `json:"user"`
		SMS struct {
			OTP string `json:"otp"`
		} `json:"sms"`
	}
	if json.Unmarshal(event.GetBody(), &payload) != nil || payload.SMS.OTP == "" {
		return errorResp(400, "invalid_payload", "SMS hook payload invalid", "")
	}
	phone := payload.User.Phone
	if payload.User.PhoneChange != "" {
		phone = payload.User.PhoneChange
	}
	phone, err := normalizePhone(phone)
	if err != nil || len(payload.SMS.OTP) < 4 || len(payload.SMS.OTP) > 10 {
		return errorResp(400, "invalid_payload", "SMS destination or code invalid", "")
	}
	if err := sendTencentSMSOTP(phone, payload.SMS.OTP); err != nil {
		return errorResp(503, "sms_delivery_failed", "SMS delivery failed", "")
	}
	return jsonResp(200, map[string]any{}, "")
}

func sha256HexBytes(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func hmacSHA256(key []byte, value string) []byte {
	mac := hmac.New(sha256.New, key)
	mac.Write([]byte(value))
	return mac.Sum(nil)
}

func sendTencentSMSOTP(phone, code string) error {
	id := env("TENCENT_SECRET_ID", "")
	key := env("TENCENT_SECRET_KEY", "")
	appID := env("TENCENT_SMS_SDK_APP_ID", "")
	sign := env("TENCENT_SMS_SIGN_NAME", "")
	template := env("TENCENT_SMS_TEMPLATE_ID", "")
	if id == "" || key == "" || appID == "" || sign == "" || template == "" {
		return errors.New("Tencent SMS is not configured")
	}
	payload, _ := json.Marshal(map[string]any{
		"PhoneNumberSet": []string{phone}, "SmsSdkAppId": appID,
		"SignName": sign, "TemplateId": template,
		"TemplateParamSet": []string{code, "10"},
	})
	const host = "sms.tencentcloudapi.com"
	now := time.Now().UTC()
	date := now.Format("2006-01-02")
	timestamp := now.Unix()
	canonicalHeaders := "content-type:application/json; charset=utf-8\nhost:" + host + "\nx-tc-action:sendsms\n"
	signedHeaders := "content-type;host;x-tc-action"
	canonicalRequest := "POST\n/\n\n" + canonicalHeaders + "\n" + signedHeaders + "\n" + sha256HexBytes(payload)
	scope := date + "/sms/tc3_request"
	return sendTencentSignedRequest(id, key, host, scope, date, timestamp, canonicalRequest, signedHeaders, payload)
}

func sendTencentSignedRequest(id, key, host, scope, date string, timestamp int64, canonicalRequest, signedHeaders string, payload []byte) error {
	stringToSign := "TC3-HMAC-SHA256\n" + strconv.FormatInt(timestamp, 10) + "\n" + scope + "\n" + sha256HexBytes([]byte(canonicalRequest))
	secretDate := hmacSHA256([]byte("TC3"+key), date)
	secretService := hmacSHA256(secretDate, "sms")
	secretSigning := hmacSHA256(secretService, "tc3_request")
	signature := hex.EncodeToString(hmacSHA256(secretSigning, stringToSign))
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, http.MethodPost, "https://"+host+"/", bytes.NewReader(payload))
	req.Header.Set("Content-Type", "application/json; charset=utf-8")
	req.Header.Set("Host", host)
	req.Header.Set("X-TC-Action", "SendSms")
	req.Header.Set("X-TC-Version", "2021-01-11")
	req.Header.Set("X-TC-Timestamp", strconv.FormatInt(timestamp, 10))
	req.Header.Set("X-TC-Region", "ap-guangzhou")
	req.Header.Set("Authorization", "TC3-HMAC-SHA256 Credential="+id+"/"+scope+", SignedHeaders="+signedHeaders+", Signature="+signature)
	resp, err := httpClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	var result struct {
		Response struct {
			Error *struct {
				Code string `json:"Code"`
			} `json:"Error"`
			Status []struct {
				Code string `json:"Code"`
			} `json:"SendStatusSet"`
		} `json:"Response"`
	}
	if resp.StatusCode != http.StatusOK || json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&result) != nil ||
		result.Response.Error != nil || len(result.Response.Status) != 1 || result.Response.Status[0].Code != "Ok" {
		return errors.New("Tencent SMS rejected OTP")
	}
	return nil
}
