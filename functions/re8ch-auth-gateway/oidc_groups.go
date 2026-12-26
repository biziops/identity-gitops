package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"sort"
	"strconv"
	"strings"
)

// The organization database is the authority for durable tenant and platform
// roles. Legacy external groups remain short-lived observations.
func canonicalOIDCGroups(subject string) ([]string, error) {
	idText, ok := strings.CutPrefix(subject, "re8ch:user:")
	if !ok {
		return nil, errors.New("invalid broker subject")
	}
	id, err := strconv.ParseInt(idText, 10, 64)
	if err != nil || id <= 0 {
		return nil, errors.New("invalid broker subject")
	}
	auth := identityServiceAuth()
	if auth == "" {
		return nil, errors.New("identity service authentication unavailable")
	}
	input, _ := json.Marshal(map[string]int64{"p_legacy_user_id": id})
	req, err := http.NewRequest(http.MethodPost, identityRWURL+"/rpc/auth_broker_groups", bytes.NewReader(input))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", auth)
	req.Header.Set("Content-Type", "application/json")
	resp, err := httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, errors.New("identity group projection unavailable")
	}
	var groups []string
	if err := json.NewDecoder(io.LimitReader(resp.Body, 8192)).Decode(&groups); err != nil {
		return nil, err
	}
	return groups, nil
}

func combineOIDCGroups(observed, canonical []string) []string {
	unique := make(map[string]bool, len(observed)+len(canonical))
	for _, group := range append(observed, canonical...) {
		if group != "" {
			unique[group] = true
		}
	}
	groups := make([]string, 0, len(unique))
	for group := range unique {
		groups = append(groups, group)
	}
	sort.Strings(groups)
	return groups
}
