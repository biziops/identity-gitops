package main

import (
	"encoding/json"
	nuclio "github.com/nuclio/nuclio-sdk-go"
	"mime"
	"strings"
)

const catalogPath = "/v1/catalog/tools"
const mcpPath = "/v1/catalog/mcp"
const catalogTool = "bifurcate_catalog_action"

var catalogActions = []string{"register", "submit", "request", "validate", "approve", "publish", "activate", "status", "withdraw"}

type object = map[string]any

func catalogSchema() object {
	return object{"type": "object", "required": []string{"action", "input"}, "additionalProperties": false,
		"properties": object{"action": object{"type": "string", "enum": catalogActions}, "input": object{"type": "object", "minProperties": 1}}}
}

// Both transports resolve the subject and organization on each request.
// Do not mix a browser cookie with the public API's bearer identity.
func catalogRoute(event nuclio.Event, path, origin string) nuclio.Response {
	fail := func(code int, msg string) nuclio.Response { return response(code, object{"error": msg}, origin) }
	if origin != "" && origin != "https://auth.re8ch.com" {
		return fail(403, "invalid_origin")
	}
	bearer := event.GetHeaderString("Authorization")
	if !strings.HasPrefix(bearer, "Bearer ") || len(bearer) <= 7 {
		return fail(401, "bearer_required")
	}
	media, _, err := mime.ParseMediaType(event.GetHeaderString("Content-Type"))
	if err != nil || media != "application/json" {
		return fail(415, "json_required")
	}
	var req map[string]json.RawMessage
	if len(event.GetBody()) > 1<<20 || json.Unmarshal(event.GetBody(), &req) != nil || req == nil {
		return fail(400, "invalid_request")
	}
	id, err := authenticateHeaders(bearer, "")
	if err != nil {
		return fail(401, "unauthorized")
	}
	owner, err := resolveTenant(bearer, "", id.Subject, true)
	if err != nil {
		switch err {
		case errCatalogUnavailable:
			return fail(503, "catalog_context_unavailable")
		case errCatalogSelection:
			return fail(409, "active_organization_required")
		case errCatalogSession:
			return fail(401, "unauthorized")
		default:
			return fail(403, "tenant_manager_required")
		}
	}
	var rpcID json.RawMessage
	reply := func(key string, value any) nuclio.Response {
		return response(200, object{"jsonrpc": "2.0", "id": rpcID, key: value}, origin)
	}
	invalid := func(code int, msg string) nuclio.Response {
		return reply("error", object{"code": code, "message": msg})
	}
	if path == mcpPath {
		var msg struct {
			JSONRPC, Method string
			ID              json.RawMessage
			Params          struct {
				Name, ProtocolVersion string
				Arguments             map[string]json.RawMessage
			}
		}
		if json.Unmarshal(event.GetBody(), &msg) != nil || msg.JSONRPC != "2.0" {
			return invalid(-32600, "Invalid request")
		}
		if msg.Method == "notifications/initialized" && len(msg.ID) == 0 {
			return nuclio.Response{StatusCode: 202}
		}
		if len(msg.ID) == 0 || !(msg.ID[0] == '"' || msg.ID[0] == '-' || msg.ID[0] >= '0' && msg.ID[0] <= '9') {
			return invalid(-32600, "Invalid id")
		}
		rpcID = msg.ID
		switch msg.Method {
		case "initialize":
			version := msg.Params.ProtocolVersion
			switch version {
			case "2025-03-26", "2025-06-18", "2025-11-25":
			default:
				version = "2025-06-18"
			}
			return reply("result", object{"protocolVersion": version, "capabilities": object{"tools": object{}}, "serverInfo": object{"name": "bifurcate-catalog", "version": "1.0.0"}})
		case "ping":
			return reply("result", object{})
		case "tools/list":
			return reply("result", object{"tools": []object{{"name": catalogTool, "description": "For a bound service, register takes name, operationKey, revisionNumber and tools (name, inputSchema, optional description). It submits a revision and requests review atomically. Approval and publication require a second manager.", "inputSchema": catalogSchema()}}})
		case "tools/call":
			if msg.Params.Name != catalogTool {
				return invalid(-32602, "Unknown tool")
			}
			req = msg.Params.Arguments
		default:
			return invalid(-32601, "Method not found")
		}
	}
	var action string
	var input map[string]json.RawMessage
	valid := len(req) == 2 && json.Unmarshal(req["action"], &action) == nil && json.Unmarshal(req["input"], &input) == nil && len(input) > 0
	known := false
	for _, v := range catalogActions {
		if v == action {
			known = true
		}
	}
	if !valid || !known {
		if path == mcpPath {
			return invalid(-32602, "Invalid catalog input")
		}
		return fail(400, "invalid_catalog_input")
	}
	out, err := rpc("mcp_catalog_action", object{"p_owner": owner, "p_actor": id.Subject, "p_action": action, "p_input": input}, false)
	if err != nil || len(out) == 0 {
		if path == mcpPath {
			return invalid(-32603, "Catalog operation failed; check status before retrying")
		}
		return fail(502, "catalog_operation_failed")
	}
	if path == mcpPath {
		raw, _ := json.Marshal(out)
		return reply("result", object{"content": []object{{"type": "text", "text": string(raw)}}, "structuredContent": out})
	}
	return response(200, out, origin)
}
