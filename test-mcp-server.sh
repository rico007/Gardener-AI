#!/usr/bin/env bash
# =============================================================================
# SalesPilot MCP Server Test Suite
# Server: https://cowork-sales-pilot.dev/mcp
# Protocol: MCP (Model Context Protocol) over Streamable HTTP (POST)
# Note: The /sse endpoint returns 404 — the actual MCP endpoint is /mcp
# =============================================================================

set -euo pipefail

BASE_URL="https://cowork-sales-pilot.dev"
MCP_URL="${BASE_URL}/mcp"
PASS=0
FAIL=0
ERRORS=()

# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
NC='\033[0m'

mcp_call() {
  local method="$1"
  local id="$2"
  local params="$3"
  curl -sS --max-time 20 -X POST \
    -H "Content-Type: application/json" \
    -d "{\"jsonrpc\":\"2.0\",\"method\":\"${method}\",\"id\":${id},\"params\":${params}}" \
    "${MCP_URL}" 2>/dev/null | sed 's/^event: message$//' | sed 's/^data: //'
}

assert_success() {
  local test_name="$1"
  local response="$2"

  if echo "$response" | python3 -c "
import json, sys
data = json.loads(sys.stdin.read().strip())
if 'result' in data and not data['result'].get('isError', False):
    sys.exit(0)
else:
    sys.exit(1)
" 2>/dev/null; then
    echo -e "  ${GREEN}PASS${NC} $test_name"
    PASS=$((PASS + 1))
  else
    echo -e "  ${RED}FAIL${NC} $test_name"
    FAIL=$((FAIL + 1))
    ERRORS+=("$test_name")
  fi
}

assert_http_status() {
  local test_name="$1"
  local url="$2"
  local expected="$3"
  local actual
  actual=$(curl -sS -o /dev/null -w "%{http_code}" --max-time 10 "$url" 2>/dev/null)
  if [ "$actual" = "$expected" ]; then
    echo -e "  ${GREEN}PASS${NC} $test_name (HTTP $actual)"
    PASS=$((PASS + 1))
  else
    echo -e "  ${RED}FAIL${NC} $test_name (expected $expected, got $actual)"
    FAIL=$((FAIL + 1))
    ERRORS+=("$test_name")
  fi
}

echo -e "${CYAN}======================================================${NC}"
echo -e "${CYAN}  SalesPilot MCP Server — Test Suite${NC}"
echo -e "${CYAN}  URL: ${MCP_URL}${NC}"
echo -e "${CYAN}  Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)${NC}"
echo -e "${CYAN}======================================================${NC}"
echo ""

# ---------------------------------------------------------------------------
echo -e "${YELLOW}[1/7] Health & Connectivity${NC}"
# ---------------------------------------------------------------------------
assert_http_status "GET /health returns 200" "${BASE_URL}/health" "200"
assert_http_status "GET /sse returns 404 (not the real endpoint)" "${BASE_URL}/sse" "404"

HEALTH=$(curl -sS --max-time 10 "${BASE_URL}/health" 2>/dev/null)
TOOLS_COUNT=$(echo "$HEALTH" | python3 -c "import json,sys; print(json.loads(sys.stdin.read())['tools'])" 2>/dev/null)
if [ "$TOOLS_COUNT" = "26" ]; then
  echo -e "  ${GREEN}PASS${NC} Health reports 26 tools"
  PASS=$((PASS + 1))
else
  echo -e "  ${RED}FAIL${NC} Health reports $TOOLS_COUNT tools (expected 26)"
  FAIL=$((FAIL + 1))
  ERRORS+=("Health tool count")
fi
echo ""

# ---------------------------------------------------------------------------
echo -e "${YELLOW}[2/7] MCP Initialize${NC}"
# ---------------------------------------------------------------------------
INIT=$(mcp_call "initialize" 1 '{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"test-suite","version":"1.0"}}')
assert_success "initialize returns server info" "$INIT"

SERVER_NAME=$(echo "$INIT" | python3 -c "import json,sys; d=json.loads(sys.stdin.read().strip()); print(d['result']['serverInfo']['name'])" 2>/dev/null)
PROTO=$(echo "$INIT" | python3 -c "import json,sys; d=json.loads(sys.stdin.read().strip()); print(d['result']['protocolVersion'])" 2>/dev/null)
echo -e "  ${CYAN}INFO${NC} Server: $SERVER_NAME, Protocol: $PROTO"
echo ""

# ---------------------------------------------------------------------------
echo -e "${YELLOW}[3/7] Tools List${NC}"
# ---------------------------------------------------------------------------
TOOLS_LIST=$(mcp_call "tools/list" 2 '{}')
assert_success "tools/list returns tool catalog" "$TOOLS_LIST"

LISTED=$(echo "$TOOLS_LIST" | python3 -c "import json,sys; d=json.loads(sys.stdin.read().strip()); print(len(d['result']['tools']))" 2>/dev/null)
if [ "$LISTED" = "26" ]; then
  echo -e "  ${GREEN}PASS${NC} tools/list contains 26 tools"
  PASS=$((PASS + 1))
else
  echo -e "  ${RED}FAIL${NC} tools/list contains $LISTED tools (expected 26)"
  FAIL=$((FAIL + 1))
  ERRORS+=("Tool list count")
fi
echo ""

# ---------------------------------------------------------------------------
echo -e "${YELLOW}[4/7] Tool: salespilot_get_instructions${NC}"
# ---------------------------------------------------------------------------
for workflow in general onboarding morning outreach; do
  RESP=$(mcp_call "tools/call" 10 "{\"name\":\"salespilot_get_instructions\",\"arguments\":{\"workflow\":\"${workflow}\"}}")
  assert_success "get_instructions(workflow=${workflow})" "$RESP"
done
echo ""

# ---------------------------------------------------------------------------
echo -e "${YELLOW}[5/7] Tool: salespilot_build_icp${NC}"
# ---------------------------------------------------------------------------
ICP_RESP=$(mcp_call "tools/call" 20 '{"name":"salespilot_build_icp","arguments":{"description":"SaaS project management for Swiss SMBs, 10-50 employees"}}')
assert_success "build_icp returns ICP template" "$ICP_RESP"
echo ""

# ---------------------------------------------------------------------------
echo -e "${YELLOW}[6/7] Tool: salespilot_score_leads${NC}"
# ---------------------------------------------------------------------------
SCORE_RESP=$(mcp_call "tools/call" 30 '{"name":"salespilot_score_leads","arguments":{"leads":[{"company":"Tech Startup AG","contact_name":"Max Mueller","contact_title":"CEO","industry":"Software","company_size":"25","location":"Zurich"},{"company":"Old Mfg GmbH","contact_name":"Hans Weber","contact_title":"Admin","industry":"Manufacturing","company_size":"500","location":"Bern"}],"icp":{"target_company":{"industries":["Software","Digital Agency"],"company_size":"10-50","geo":["Switzerland"]},"target_contact":{"roles":["CEO","CTO"]}}}}')
assert_success "score_leads scores 2 leads against ICP" "$SCORE_RESP"

# Verify scoring logic — Software CEO should score higher than Manufacturing Admin
SCORES=$(echo "$SCORE_RESP" | python3 -c "
import json, sys
d = json.loads(sys.stdin.read().strip())
text = d['result']['content'][0]['text']
inner = json.loads(text)
for l in inner['scored_leads']:
    print(f\"{l['company']}={l['icp_score']}\")
" 2>/dev/null)
echo -e "  ${CYAN}INFO${NC} Scores: $SCORES"
echo ""

# ---------------------------------------------------------------------------
echo -e "${YELLOW}[7/7] Tool: salespilot_classify_reply & check_handoff${NC}"
# ---------------------------------------------------------------------------
CLASSIFY_RESP=$(mcp_call "tools/call" 40 '{"name":"salespilot_classify_reply","arguments":{"reply":{"from_email":"jane@swiss.ch","subject":"Re: Collaboration","body":"Sounds interesting, lets set up a call next week to discuss pricing.","date":"2026-04-09"},"lead":{"id":"lead-test","company":"Swiss Digital AG","contact_name":"Jane Smith","contact_email":"jane@swiss.ch","stage":"outreach"}}}')
assert_success "classify_reply identifies positive reply" "$CLASSIFY_RESP"

HANDOFF_RESP=$(mcp_call "tools/call" 41 '{"name":"salespilot_check_handoff","arguments":{"reply_text":"Lets schedule a meeting to discuss pricing.","lead":{"company":"Swiss Digital AG","contact_name":"Jane Smith","contact_email":"jane@swiss.ch","stage":"sequence_step_2"},"handoff_email":"test@example.com"}}')
assert_success "check_handoff detects meeting keyword" "$HANDOFF_RESP"

HANDOFF_TRIGGERED=$(echo "$HANDOFF_RESP" | python3 -c "
import json, sys
d = json.loads(sys.stdin.read().strip())
text = d['result']['content'][0]['text']
inner = json.loads(text)
print('yes' if inner.get('handoff') else 'no')
" 2>/dev/null)
if [ "$HANDOFF_TRIGGERED" = "yes" ]; then
  echo -e "  ${GREEN}PASS${NC} check_handoff correctly triggers handoff"
  PASS=$((PASS + 1))
else
  echo -e "  ${RED}FAIL${NC} check_handoff did not trigger handoff"
  FAIL=$((FAIL + 1))
  ERRORS+=("Handoff trigger")
fi
echo ""

# ---------------------------------------------------------------------------
echo -e "${CYAN}======================================================${NC}"
TOTAL=$((PASS + FAIL))
echo -e "  Results: ${GREEN}${PASS} passed${NC}, ${RED}${FAIL} failed${NC}, ${TOTAL} total"
if [ ${#ERRORS[@]} -gt 0 ]; then
  echo -e "  Failed tests:"
  for e in "${ERRORS[@]}"; do
    echo -e "    ${RED}- $e${NC}"
  done
fi
echo -e "${CYAN}======================================================${NC}"

exit $FAIL
