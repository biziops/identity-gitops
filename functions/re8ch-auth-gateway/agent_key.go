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
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

type deviceProof struct {
	KeyID     string `json:"keyId"`
	Challenge string `json:"challenge"`
	Signature string `json:"signature"`
}

func deviceVerify(p deviceProof, public string) bool {
	decode := base64.RawURLEncoding.Strict().DecodeString
	pub, e := decode(public)
	sig, f := decode(p.Signature)
	return e == nil && f == nil && len(pub) == ed25519.PublicKeySize && ed25519.Verify(pub, []byte(p.Challenge), sig)
}
func agentKeyLogin(event nuclio.Event, path string) nuclio.Response {
	deny := func() nuclio.Response {
		return errorResp(401, "invalid_agent_proof", "Agent authentication denied", "")
	}
	body := event.GetBody()
	if len(body) > 1024 || originOf(event) != "" {
		return deny()
	}
	var p deviceProof
	d := json.NewDecoder(bytes.NewReader(body))
	d.DisallowUnknownFields()
	if d.Decode(&p) != nil || d.Decode(new(any)) != io.EOF || !orgUserID.MatchString(p.KeyID) {
		return deny()
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	args := map[string]any{"p_key": p.KeyID}
	if path == "/v2/agent-session/key/challenge" {
		if p.Signature != "" || p.Challenge != "" {
			return deny()
		}
		var value struct {
			Challenge string `json:"challenge"`
		}
		if maaPrivateRPC(ctx, "agent_key_challenge", args, &value) != nil || value.Challenge == "" {
			return deny()
		}
		return jsonResp(200, value, "")
	}
	if p.Challenge == "" || p.Signature == "" {
		return deny()
	}
	args["p_challenge"] = p.Challenge
	var binding struct {
		Public string `json:"publicKey"`
	}
	if maaPrivateRPC(ctx, "agent_key_lookup", args, &binding) != nil || !deviceVerify(p, binding.Public) {
		return deny()
	}
	var token [32]byte
	if _, err := rand.Read(token[:]); err != nil {
		return deny()
	}
	bearer := base64.RawURLEncoding.EncodeToString(token[:])
	sum := sha256.Sum256([]byte(bearer))
	args["p_hash"] = hex.EncodeToString(sum[:])
	args["p_public"] = binding.Public
	var session struct {
		Expires string `json:"expiresAt"`
	}
	if maaPrivateRPC(ctx, "agent_key_exchange", args, &session) != nil || session.Expires == "" {
		return deny()
	}
	r := jsonResp(200, map[string]string{"accessToken": bearer, "expiresAt": session.Expires, "audience": "centurion", "scope": "agent:identity"}, "")
	r.Headers["Cache-Control"] = "no-store"
	return r
}
