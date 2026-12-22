package main

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"io"
	"regexp"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

// Node endpoints serve the 8i node program on a personal computer. The owner approves
// a node through api.node_key_review with their own session, never through this file.

const nodeVerification = "https://eighti.service.re8ch.com/hive/#pair"

var nodeBearer = regexp.MustCompile(`^Bearer (8in_[A-Za-z0-9_-]{43})$`)

type nodeInput struct {
	Public    string `json:"publicKey"`
	Name      string `json:"name"`
	Platform  string `json:"platform"`
	NodeID    string `json:"nodeId"`
	Challenge string `json:"challenge"`
	Signature string `json:"signature"`
}

func nodeHash(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

func nodeReply(status int, value any) nuclio.Response {
	r := jsonResp(status, value, "")
	r.Headers["Cache-Control"] = "no-store"
	return r
}

func nodeKey(event nuclio.Event, action string) nuclio.Response {
	deny := func() nuclio.Response { return errorResp(401, "invalid_node_proof", "Node authentication denied", "") }
	// The node program is not a browser. No page may drive these endpoints.
	if originOf(event) != "" {
		return deny()
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if action == "identity" || action == "leave" {
		match := nodeBearer.FindStringSubmatch(event.GetHeaderString("Authorization"))
		if match == nil {
			return deny()
		}
		var value map[string]any
		if maaPrivateRPC(ctx, "node_key_"+action, map[string]any{"p_hash": nodeHash(match[1])}, &value) != nil {
			return errorResp(503, "identity_unavailable", "Identity is unavailable", "")
		}
		if value["nodeId"] == nil {
			return deny()
		}
		return nodeReply(200, value)
	}
	body := event.GetBody()
	var in nodeInput
	d := json.NewDecoder(bytes.NewReader(body))
	d.DisallowUnknownFields()
	if len(body) > 1024 || d.Decode(&in) != nil || d.Decode(new(any)) != io.EOF {
		return errorResp(400, "invalid_request", "Invalid node request", "")
	}
	switch action {
	case "pair":
		key, err := base64.RawURLEncoding.Strict().DecodeString(in.Public)
		if err != nil || len(key) != ed25519.PublicKeySize || strings.TrimSpace(in.Name) == "" || len([]rune(in.Name)) > 60 ||
			(in.Platform != "macos" && in.Platform != "linux") || in.NodeID+in.Challenge+in.Signature != "" {
			return errorResp(400, "invalid_request", "Invalid node request", "")
		}
		var made struct {
			NodeID  string `json:"nodeId"`
			Code    string `json:"userCode"`
			Expires string `json:"expiresAt"`
		}
		if maaPrivateRPC(ctx, "node_key_request", map[string]any{"p_public": in.Public, "p_name": in.Name, "p_platform": in.Platform}, &made) != nil || len(made.Code) != 8 {
			return errorResp(503, "pairing_unavailable", "Pairing is unavailable", "")
		}
		return nodeReply(200, map[string]any{"nodeId": made.NodeID, "userCode": made.Code[:4] + "-" + made.Code[4:],
			"verificationUri": nodeVerification, "expiresAt": made.Expires, "interval": 3})
	case "challenge":
		if !orgUserID.MatchString(in.NodeID) || in.Public+in.Name+in.Platform+in.Challenge+in.Signature != "" {
			return deny()
		}
		var value struct {
			State     string `json:"state"`
			Challenge string `json:"challenge,omitempty"`
		}
		if maaPrivateRPC(ctx, "node_key_challenge", map[string]any{"p_node": in.NodeID}, &value) != nil || value.State == "" {
			return errorResp(503, "identity_unavailable", "Identity is unavailable", "")
		}
		return nodeReply(200, value)
	case "token":
		if !orgUserID.MatchString(in.NodeID) || in.Challenge == "" || in.Signature == "" || in.Public+in.Name+in.Platform != "" {
			return deny()
		}
		args := map[string]any{"p_node": in.NodeID, "p_challenge": in.Challenge}
		var binding struct {
			Public string `json:"publicKey"`
		}
		// The prefix keeps a node key from ever signing a proof for another protocol.
		if !strings.HasPrefix(in.Challenge, "userhub:node:v1:"+in.NodeID+":") || maaPrivateRPC(ctx, "node_key_lookup", args, &binding) != nil ||
			!deviceVerify(deviceProof{Challenge: in.Challenge, Signature: in.Signature}, binding.Public) {
			return deny()
		}
		var raw [32]byte
		if _, err := rand.Read(raw[:]); err != nil {
			return deny()
		}
		token := "8in_" + base64.RawURLEncoding.EncodeToString(raw[:])
		args["p_public"], args["p_hash"] = binding.Public, nodeHash(token)
		var session struct {
			Expires string `json:"expiresAt"`
		}
		if maaPrivateRPC(ctx, "node_key_exchange", args, &session) != nil || session.Expires == "" {
			return deny()
		}
		return nodeReply(200, map[string]string{"accessToken": token, "expiresAt": session.Expires, "audience": "8i-node", "scope": "node:tasks"})
	}
	return errorResp(404, "not_found", "Not found", "")
}
