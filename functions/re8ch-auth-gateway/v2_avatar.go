package main

import (
	"bytes"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha1"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image/jpeg"
	"net/http"
	"net/url"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

var avatarBucket = env("IDENTITY_AVATAR_COS_BUCKET", "re8ch-avatars-1301339749")
var avatarRegion = env("IDENTITY_AVATAR_COS_REGION", "ap-guangzhou")
var avatarCosSecretID = env("IDENTITY_AVATAR_COS_SECRET_ID", "")
var avatarCosSecretKey = env("IDENTITY_AVATAR_COS_SECRET_KEY", "")

func avatarCOSAuthorization(method, path, host, contentType string) string {
	now := time.Now().Unix()
	keyTime := fmt.Sprintf("%d;%d", now, now+600)
	mac := hmac.New(sha1.New, []byte(avatarCosSecretKey))
	mac.Write([]byte(keyTime))
	signKey := hex.EncodeToString(mac.Sum(nil))
	headerList := "content-type;host"
	canonical := "content-type=" + url.QueryEscape(contentType) + "&host=" + url.QueryEscape(host)
	httpString := strings.ToLower(method) + "\n" + path + "\n\n" + canonical + "\n"
	digest := sha1.Sum([]byte(httpString))
	stringToSign := "sha1\n" + keyTime + "\n" + hex.EncodeToString(digest[:]) + "\n"
	mac = hmac.New(sha1.New, []byte(signKey))
	mac.Write([]byte(stringToSign))
	return fmt.Sprintf("q-sign-algorithm=sha1&q-ak=%s&q-sign-time=%s&q-key-time=%s&q-header-list=%s&q-url-param-list=&q-signature=%s",
		avatarCosSecretID, keyTime, keyTime, headerList, hex.EncodeToString(mac.Sum(nil)))
}

func putAvatarCOS(key string, content []byte) error {
	if avatarCosSecretID == "" || avatarCosSecretKey == "" {
		return errors.New("avatar storage is unavailable")
	}
	host := avatarBucket + ".cos." + avatarRegion + ".myqcloud.com"
	path := "/" + key
	req, err := http.NewRequest(http.MethodPut, "https://"+host+path, bytes.NewReader(content))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "image/jpeg")
	req.Header.Set("Authorization", avatarCOSAuthorization("PUT", path, host, "image/jpeg"))
	resp, err := httpClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		return fmt.Errorf("avatar storage returned %d", resp.StatusCode)
	}
	return nil
}

func avatarServiceRPC(userID, key string) error {
	payload, _ := json.Marshal(map[string]string{"p_user_id": userID, "p_object_key": key})
	req, err := http.NewRequest(http.MethodPost, identityRWURL+"/rpc/commit_avatar_upload", bytes.NewReader(payload))
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", identityServiceAuth())
	req.Header.Set("Content-Type", "application/json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("avatar profile update returned %d", resp.StatusCode)
	}
	return nil
}

func v2AvatarUpload(event nuclio.Event) nuclio.Response {
	origin := originOf(event)
	auth, err := v2Bearer(event)
	if err != nil {
		return errorResp(401, "unauthorized", "Sign in required", origin)
	}
	var user struct {
		ID string `json:"id"`
	}
	if err := v2GetJSON(identityAuthBackendURL()+"/user", auth, &user); err != nil || user.ID == "" {
		return identityValidationFailure(err, origin)
	}
	if len(event.GetBody()) > 1600000 {
		return errorResp(413, "image_too_large", "Avatar is too large", origin)
	}
	var body struct {
		ImageBase64 string `json:"imageBase64"`
	}
	if json.Unmarshal(event.GetBody(), &body) != nil {
		return errorResp(400, "invalid_image", "Invalid image", origin)
	}
	content, err := base64.StdEncoding.DecodeString(body.ImageBase64)
	if err != nil || len(content) > 1000000 || len(content) < 100 {
		return errorResp(400, "invalid_image", "Use a JPEG under 1 MB", origin)
	}
	config, err := jpeg.DecodeConfig(bytes.NewReader(content))
	if err != nil || config.Width < 16 || config.Height < 16 || config.Width > 1024 || config.Height > 1024 {
		return errorResp(400, "invalid_image", "Use a JPEG up to 1024 pixels", origin)
	}
	image, err := jpeg.Decode(bytes.NewReader(content))
	if err != nil {
		return errorResp(400, "invalid_image", "Invalid JPEG data", origin)
	}
	var normalized bytes.Buffer
	if jpeg.Encode(&normalized, image, &jpeg.Options{Quality: 85}) != nil || normalized.Len() > 1000000 {
		return errorResp(400, "invalid_image", "Image could not be normalized", origin)
	}
	random := make([]byte, 16)
	if _, err = rand.Read(random); err != nil {
		return errorResp(500, "server_error", "Upload failed", origin)
	}
	key := "avatars/" + user.ID + "/" + hex.EncodeToString(random) + ".jpg"
	if err = putAvatarCOS(key, normalized.Bytes()); err != nil {
		return errorResp(503, "storage_unavailable", "Avatar storage unavailable", origin)
	}
	if err = avatarServiceRPC(user.ID, key); err != nil {
		return errorResp(503, "profile_unavailable", "Avatar profile unavailable", origin)
	}
	return jsonResp(200, map[string]string{"objectKey": key, "url": "https://" + avatarBucket + ".cos." + avatarRegion + ".myqcloud.com/" + key}, origin)
}
