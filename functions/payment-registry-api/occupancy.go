package main

import (
	"bytes"
	"encoding/json"
	"io"
	"regexp"
	"strings"
	"time"

	nuclio "github.com/nuclio/nuclio-sdk-go"
)

var occupancyEventID = regexp.MustCompile("^ue_[0-9a-f]{32}$")

// Keep the collector's original JSON numbers through PostgREST. The database
// validates the meter, its unit, tenant authority and canonical event identity.
func occupancyBatch(body []byte) ([]any, map[string]bool, bool) {
	var envelope map[string]any
	d := json.NewDecoder(bytes.NewReader(body))
	d.UseNumber()
	if d.Decode(&envelope) != nil || len(envelope) != 1 || d.Decode(new(any)) != io.EOF {
		return nil, nil, false
	}
	events, _ := envelope["events"].([]any)
	if len(events) < 1 || len(events) > 100 {
		return nil, nil, false
	}
	ids := make(map[string]bool, len(events))
	for _, item := range events {
		row := object(item)
		id := text(row["eventId"])
		quantity, numeric := row["quantity"].(json.Number)
		_, dimensions := row["dimensions"].(map[string]any)
		if len(row) != 16 || !occupancyEventID.MatchString(id) || ids[id] || !numeric || strings.HasPrefix(quantity.String(), "-") ||
			!dimensions || row["pricingApplied"] != false || row["accountingPosted"] != false ||
			row["schemaVersion"] != "usage.re8ch.com/v1" || !strings.HasPrefix(text(row["meter"]), "occupancy.") {
			return nil, nil, false
		}
		for _, key := range []string{"tenantRef", "resourceRef", "serviceClass", "unit", "regionRef", "sourceOperationId"} {
			if strings.TrimSpace(text(row[key])) == "" {
				return nil, nil, false
			}
		}
		for _, key := range []string{"periodStart", "periodEnd", "observedAt"} {
			if _, err := time.Parse(time.RFC3339Nano, text(row[key])); err != nil {
				return nil, nil, false
			}
		}
		ids[id] = true
	}
	return events, ids, true
}

func nativeOccupancyObservation(event nuclio.Event, method, origin string) nuclio.Response {
	if method != "POST" {
		return response(405, map[string]any{"error": "method_not_allowed"}, origin)
	}
	bearer, ok := strings.CutPrefix(event.GetHeaderString("Authorization"), "Bearer ")
	if !ok || !usageCollectorAuthorized(strings.TrimSpace(bearer)) {
		return response(401, map[string]any{"error": "unauthorized"}, origin)
	}
	events, ids, valid := occupancyBatch(event.GetBody())
	if !valid {
		return response(400, map[string]any{"error": "invalid_observation_batch"}, origin)
	}
	out, status := ledgerRPC("bifurcate_occupancy_observe", map[string]any{"p_events": events, "p_source": "platform-bifurcate"}, false)
	if status != 200 {
		return response(status, map[string]any{"error": "observation_rejected"}, origin)
	}
	// An incomplete, duplicated or unrelated acknowledgement must never drain an outbox.
	accepted, _ := object(out)["accepted"].([]any)
	for _, ack := range accepted {
		delete(ids, text(ack))
	}
	if len(accepted) != len(events) || len(ids) != 0 {
		return response(503, map[string]any{"error": "invalid_observation_receipt"}, origin)
	}
	return response(201, out, origin)
}
