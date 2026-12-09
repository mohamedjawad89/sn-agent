#!/usr/bin/env bash
# mcp-list.sh <url> <token|-> <virtual server|->: the tool names an agent is offered (initialize, initialized,
# tools/list), one per line, sorted; on a refused handshake prints "REFUSED <http code>" and exits 1.
set -euo pipefail
url=$1 tok=$2 vs=$3
h=(-H 'content-type: application/json' -H 'accept: application/json, text/event-stream')
[ "$vs" = - ] || h+=(-H "X-Mcp-Virtualserver: $vs")
[ "$tok" = - ] || h+=(-H "Authorization: Bearer $tok")
init='{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"evidence","version":"1"}}}'
hdrs=$(curl -sk -D - -o /dev/null "$url" "${h[@]}" -d "$init")
code=$(head -1 <<<"$hdrs" | awk '{print $2}')
[ "$code" = 200 ] || { echo "REFUSED ${code:-none}"; exit 1; }
sid=$(awk -F': ' 'tolower($1)=="mcp-session-id"{print $2}' <<<"$hdrs" | tr -d '\r')
[ -z "$sid" ] || h+=(-H "mcp-session-id: $sid")
curl -sk -o /dev/null "$url" "${h[@]}" -d '{"jsonrpc":"2.0","method":"notifications/initialized"}'
curl -sk "$url" "${h[@]}" -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | python3 -c '
import sys, json
b = sys.stdin.read().strip()
if b.startswith(("event:", "data:")):
    b = [l[6:] for l in b.splitlines() if l.startswith("data: ")][-1]
for n in sorted(t["name"] for t in json.loads(b)["result"]["tools"]): print(n)'
