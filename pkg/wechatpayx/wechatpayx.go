package wechatpayx

import (
	"bytes"
	"crypto"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

type Config struct {
	Enabled           bool
	MchID             string
	AppID             string
	SerialNo          string
	PrivateKey        string
	APIV3Key          string
	PlatformPublicKey string
	PlatformSerialNo  string
	Gateway           string
	NotifyURL         string
}

type NativeOrderRequest struct {
	OutTradeNo  string
	Description string
	AmountFen   int
	Attach      string
	ExpiresAt   time.Time
}

type NativeOrderResult struct {
	CodeURL string         `json:"code_url"`
	Raw     map[string]any `json:"raw,omitempty"`
}

type JSAPIOrderRequest struct {
	OutTradeNo  string
	Description string
	AmountFen   int
	OpenID      string
	Attach      string
	ExpiresAt   time.Time
}

type JSAPIOrderResult struct {
	PrepayID string
	Raw      map[string]any
}

type MiniPaymentParams struct {
	TimeStamp string `json:"timeStamp"`
	NonceStr  string `json:"nonceStr"`
	Package   string `json:"package"`
	SignType  string `json:"signType"`
	PaySign   string `json:"paySign"`
}

type NotifyResource struct {
	Ciphertext     string `json:"ciphertext"`
	Nonce          string `json:"nonce"`
	AssociatedData string `json:"associated_data"`
}

type NotifyBody struct {
	ID           string         `json:"id"`
	EventType    string         `json:"event_type"`
	ResourceType string         `json:"resource_type"`
	Resource     NotifyResource `json:"resource"`
	Summary      string         `json:"summary"`
}

func (c Config) normalizedGateway() string {
	if strings.TrimSpace(c.Gateway) != "" {
		return strings.TrimRight(strings.TrimSpace(c.Gateway), "/")
	}
	return "https://api.mch.weixin.qq.com"
}

func (c Config) validateBase() error {
	if !c.Enabled {
		return fmt.Errorf("微信支付未启用")
	}
	if strings.TrimSpace(c.MchID) == "" ||
		strings.TrimSpace(c.AppID) == "" ||
		strings.TrimSpace(c.SerialNo) == "" ||
		strings.TrimSpace(c.PrivateKey) == "" ||
		strings.TrimSpace(c.APIV3Key) == "" {
		return fmt.Errorf("缺少微信支付环境变量")
	}
	return nil
}

func WrapPEM(raw, kind string) string {
	text := strings.TrimSpace(strings.ReplaceAll(raw, "\\n", "\n"))
	if strings.Contains(text, "BEGIN") {
		return text
	}
	compact := strings.Join(strings.Fields(text), "")
	var lines []string
	for len(compact) > 64 {
		lines = append(lines, compact[:64])
		compact = compact[64:]
	}
	if compact != "" {
		lines = append(lines, compact)
	}
	if kind == "private" {
		return "-----BEGIN PRIVATE KEY-----\n" + strings.Join(lines, "\n") + "\n-----END PRIVATE KEY-----" // gitleaks:allow -- PEM framing, not key material
	}
	return "-----BEGIN PUBLIC KEY-----\n" + strings.Join(lines, "\n") + "\n-----END PUBLIC KEY-----"
}

func ParsePrivateKey(raw string) (*rsa.PrivateKey, error) {
	block, _ := pem.Decode([]byte(WrapPEM(raw, "private")))
	if block == nil {
		return nil, fmt.Errorf("微信商户私钥格式错误")
	}
	if key, err := x509.ParsePKCS8PrivateKey(block.Bytes); err == nil {
		if pk, ok := key.(*rsa.PrivateKey); ok {
			return pk, nil
		}
	}
	return x509.ParsePKCS1PrivateKey(block.Bytes)
}

func ParsePublicKey(raw string) (*rsa.PublicKey, error) {
	block, _ := pem.Decode([]byte(WrapPEM(raw, "public")))
	if block == nil {
		return nil, fmt.Errorf("微信平台公钥格式错误")
	}
	if key, err := x509.ParsePKIXPublicKey(block.Bytes); err == nil {
		if pk, ok := key.(*rsa.PublicKey); ok {
			return pk, nil
		}
	}
	return x509.ParsePKCS1PublicKey(block.Bytes)
}

func randomNonce(size int) string {
	const chars = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789"
	buf := make([]byte, size)
	if _, err := rand.Read(buf); err != nil {
		return fmt.Sprintf("%d", time.Now().UnixNano())
	}
	out := make([]byte, size)
	for i, b := range buf {
		out[i] = chars[int(b)%len(chars)]
	}
	return string(out)
}

func Sign(privateKeyRaw string, message string) (string, error) {
	key, err := ParsePrivateKey(privateKeyRaw)
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256([]byte(message))
	signature, err := rsa.SignPKCS1v15(rand.Reader, key, crypto.SHA256, sum[:])
	if err != nil {
		return "", err
	}
	return base64.StdEncoding.EncodeToString(signature), nil
}

func Authorization(config Config, method string, path string, body []byte) (string, error) {
	timestamp := fmt.Sprintf("%d", time.Now().Unix())
	nonce := randomNonce(24)
	message := strings.ToUpper(method) + "\n" + path + "\n" + timestamp + "\n" + nonce + "\n" + string(body) + "\n"
	signature, err := Sign(config.PrivateKey, message)
	if err != nil {
		return "", err
	}
	return fmt.Sprintf(
		`WECHATPAY2-SHA256-RSA2048 mchid="%s",nonce_str="%s",timestamp="%s",serial_no="%s",signature="%s"`,
		strings.TrimSpace(config.MchID),
		nonce,
		timestamp,
		strings.TrimSpace(config.SerialNo),
		signature,
	), nil
}

func PostJSON(client *http.Client, config Config, path string, payload map[string]any) (map[string]any, error) {
	if err := config.validateBase(); err != nil {
		return nil, err
	}
	body, _ := json.Marshal(payload)
	auth, err := Authorization(config, "POST", path, body)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequest("POST", config.normalizedGateway()+path, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", auth)
	req.Header.Set("Accept", "application/json")
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "qianwen-nuclio/wechatpay")
	if client == nil {
		client = &http.Client{Timeout: 20 * time.Second}
	}
	res, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	raw, _ := io.ReadAll(res.Body)
	var out map[string]any
	_ = json.Unmarshal(raw, &out)
	if res.StatusCode < 200 || res.StatusCode >= 300 {
		if out != nil {
			if code := strings.TrimSpace(fmt.Sprint(out["code"])); code != "" {
				return nil, fmt.Errorf("%s: %s", code, strings.TrimSpace(fmt.Sprint(out["message"])))
			}
		}
		return nil, fmt.Errorf("微信支付请求失败: http %d %s", res.StatusCode, strings.TrimSpace(string(raw)))
	}
	return out, nil
}

func CreateNativeOrder(client *http.Client, config Config, request NativeOrderRequest) (NativeOrderResult, error) {
	if strings.TrimSpace(request.OutTradeNo) == "" {
		return NativeOrderResult{}, fmt.Errorf("缺少 outTradeNo")
	}
	if strings.TrimSpace(request.Description) == "" {
		return NativeOrderResult{}, fmt.Errorf("缺少 description")
	}
	if request.AmountFen <= 0 {
		return NativeOrderResult{}, fmt.Errorf("amountFen 非法")
	}
	payload := map[string]any{
		"appid":        strings.TrimSpace(config.AppID),
		"mchid":        strings.TrimSpace(config.MchID),
		"description":  request.Description,
		"out_trade_no": request.OutTradeNo,
		"notify_url":   strings.TrimSpace(config.NotifyURL),
		"amount": map[string]any{
			"total":    request.AmountFen,
			"currency": "CNY",
		},
	}
	if strings.TrimSpace(request.Attach) != "" {
		payload["attach"] = strings.TrimSpace(request.Attach)
	}
	if !request.ExpiresAt.IsZero() {
		payload["time_expire"] = request.ExpiresAt.Format(time.RFC3339)
	}
	out, err := PostJSON(client, config, "/v3/pay/transactions/native", payload)
	if err != nil {
		return NativeOrderResult{}, err
	}
	codeURL := strings.TrimSpace(fmt.Sprint(out["code_url"]))
	if codeURL == "" {
		return NativeOrderResult{}, fmt.Errorf("微信 Native 下单缺少 code_url")
	}
	return NativeOrderResult{CodeURL: codeURL, Raw: out}, nil
}

func CreateJSAPIOrder(client *http.Client, config Config, request JSAPIOrderRequest) (JSAPIOrderResult, error) {
	if strings.TrimSpace(request.OutTradeNo) == "" || strings.TrimSpace(request.Description) == "" ||
		strings.TrimSpace(request.OpenID) == "" || request.AmountFen <= 0 {
		return JSAPIOrderResult{}, fmt.Errorf("微信小程序下单参数不完整")
	}
	payload := map[string]any{
		"appid": strings.TrimSpace(config.AppID), "mchid": strings.TrimSpace(config.MchID),
		"description": request.Description, "out_trade_no": request.OutTradeNo,
		"notify_url": strings.TrimSpace(config.NotifyURL),
		"amount":     map[string]any{"total": request.AmountFen, "currency": "CNY"},
		"payer":      map[string]any{"openid": request.OpenID},
	}
	if request.Attach != "" {
		payload["attach"] = request.Attach
	}
	if !request.ExpiresAt.IsZero() {
		payload["time_expire"] = request.ExpiresAt.Format(time.RFC3339)
	}
	out, err := PostJSON(client, config, "/v3/pay/transactions/jsapi", payload)
	if err != nil {
		return JSAPIOrderResult{}, err
	}
	prepayID, _ := out["prepay_id"].(string)
	if prepayID == "" {
		return JSAPIOrderResult{}, fmt.Errorf("微信小程序下单缺少 prepay_id")
	}
	return JSAPIOrderResult{PrepayID: prepayID, Raw: out}, nil
}

func SignMiniPayment(config Config, prepayID string) (MiniPaymentParams, error) {
	if config.AppID == "" || config.PrivateKey == "" || strings.TrimSpace(prepayID) == "" {
		return MiniPaymentParams{}, fmt.Errorf("微信小程序支付签名参数不完整")
	}
	params := MiniPaymentParams{
		TimeStamp: fmt.Sprintf("%d", time.Now().Unix()),
		NonceStr:  randomNonce(24), Package: "prepay_id=" + prepayID, SignType: "RSA",
	}
	message := config.AppID + "\n" + params.TimeStamp + "\n" + params.NonceStr + "\n" + params.Package + "\n"
	signature, err := Sign(config.PrivateKey, message)
	if err != nil {
		return MiniPaymentParams{}, err
	}
	params.PaySign = signature
	return params, nil
}

// QueryNativeOrder verifies WeChat's signed response before it can be used for
// reconciliation. A network error or an unverifiable response is never payment
// evidence.
func QueryNativeOrder(client *http.Client, config Config, outTradeNo string) (map[string]any, []byte, error) {
	if err := config.validateBase(); err != nil {
		return nil, nil, err
	}
	if strings.TrimSpace(outTradeNo) == "" {
		return nil, nil, fmt.Errorf("missing out_trade_no")
	}
	path := "/v3/pay/transactions/out-trade-no/" + url.PathEscape(outTradeNo) + "?mchid=" + url.QueryEscape(config.MchID)
	auth, err := Authorization(config, "GET", path, nil)
	if err != nil {
		return nil, nil, err
	}
	req, err := http.NewRequest("GET", config.normalizedGateway()+path, nil)
	if err != nil {
		return nil, nil, err
	}
	req.Header.Set("Authorization", auth)
	req.Header.Set("Accept", "application/json")
	if client == nil {
		client = &http.Client{Timeout: 20 * time.Second}
	}
	res, err := client.Do(req)
	if err != nil {
		return nil, nil, err
	}
	defer res.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(res.Body, 1<<20))
	if err != nil {
		return nil, nil, err
	}
	if res.StatusCode != 200 {
		return nil, nil, fmt.Errorf("wechat query status %d", res.StatusCode)
	}
	headers := map[string]string{
		"Wechatpay-Timestamp": res.Header.Get("Wechatpay-Timestamp"),
		"Wechatpay-Nonce":     res.Header.Get("Wechatpay-Nonce"),
		"Wechatpay-Signature": res.Header.Get("Wechatpay-Signature"),
		"Wechatpay-Serial":    res.Header.Get("Wechatpay-Serial"),
	}
	if headers["Wechatpay-Serial"] == "" || !VerifyNotifySignature(config, headers, raw) {
		return nil, nil, fmt.Errorf("wechat query signature invalid")
	}
	var body map[string]any
	if err = json.Unmarshal(raw, &body); err != nil {
		return nil, nil, err
	}
	return body, raw, nil
}

func VerifyNotifySignature(config Config, headers map[string]string, body []byte) bool {
	if strings.TrimSpace(config.PlatformPublicKey) == "" {
		return false
	}
	timestamp := strings.TrimSpace(headers["Wechatpay-Timestamp"])
	nonce := strings.TrimSpace(headers["Wechatpay-Nonce"])
	signature := strings.TrimSpace(headers["Wechatpay-Signature"])
	serial := strings.TrimSpace(headers["Wechatpay-Serial"])
	if timestamp == "" || nonce == "" || signature == "" {
		return false
	}
	if want := strings.TrimSpace(config.PlatformSerialNo); want != "" && serial != "" && serial != want {
		return false
	}
	key, err := ParsePublicKey(config.PlatformPublicKey)
	if err != nil {
		return false
	}
	message := timestamp + "\n" + nonce + "\n" + string(body) + "\n"
	sum := sha256.Sum256([]byte(message))
	rawSig, err := base64.StdEncoding.DecodeString(signature)
	if err != nil {
		return false
	}
	return rsa.VerifyPKCS1v15(key, crypto.SHA256, sum[:], rawSig) == nil
}

func DecryptResource(config Config, resource NotifyResource) (map[string]any, error) {
	key := []byte(strings.TrimSpace(config.APIV3Key))
	if len(key) != 32 {
		return nil, fmt.Errorf("WX_PAY_API_V3_KEY 必须为 32 字节")
	}
	ciphertext, err := base64.StdEncoding.DecodeString(resource.Ciphertext)
	if err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	gcm, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	plain, err := gcm.Open(nil, []byte(resource.Nonce), ciphertext, []byte(resource.AssociatedData))
	if err != nil {
		return nil, err
	}
	var out map[string]any
	if err := json.Unmarshal(plain, &out); err != nil {
		return nil, err
	}
	return out, nil
}
