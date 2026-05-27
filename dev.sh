#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

usage() {
    cat <<EOF
Usage: ./dev.sh <subcommand> [options]

Subcommands:
  search [query]    Validate search_papers tool via MCP stdio
  help              Show this help message

Examples:
  ./dev.sh search "large language models"
  ./dev.sh search --max-results 5 "quantum computing"
  ./dev.sh search --num-retries 5 --delay-seconds 5.0 "attention mechanism"
EOF
}

cmd_search() {
    local query="test"
    local max_results=3
    local num_retries=3
    local delay_seconds=3.0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --max-results)
                max_results="$2"
                shift 2
                ;;
            --num-retries)
                num_retries="$2"
                shift 2
                ;;
            --delay-seconds)
                delay_seconds="$2"
                shift 2
                ;;
            -*)
                echo "Unknown option: $1"
                usage
                exit 1
                ;;
            *)
                query="$1"
                shift
                ;;
        esac
    done

    echo "=== Testing search_papers tool via MCP stdio ==="
    echo "Query: $query"
    echo "Max results: $max_results"
    echo "Num retries: $num_retries"
    echo "Delay seconds: $delay_seconds"
    echo ""

    uv run python - "$query" "$max_results" "$num_retries" "$delay_seconds" <<'PYTHON_SCRIPT'
import sys
import json
import subprocess
import time

query = sys.argv[1]
max_results = int(sys.argv[2])
num_retries = int(sys.argv[3])
delay_seconds = float(sys.argv[4])

proc = subprocess.Popen(
    ["uv", "run", "arxiv-mcp-server", "--num-retries", str(num_retries), "--delay-seconds", str(delay_seconds)],
    stdin=subprocess.PIPE,
    stdout=subprocess.PIPE,
    stderr=sys.stderr,
    text=True,
    bufsize=1,
)

def send_request(obj):
    msg = json.dumps(obj) + "\n"
    proc.stdin.write(msg)
    proc.stdin.flush()

def read_response(timeout=30):
    start = time.time()
    while time.time() - start < timeout:
        line = proc.stdout.readline()
        if line:
            line = line.strip()
            if line:
                return json.loads(line)
        time.sleep(0.1)
    return None

try:
    # 1. Initialize
    print("[1/4] Sending initialize request...")
    send_request({
        "jsonrpc": "2.0",
        "id": 1,
        "method": "initialize",
        "params": {
            "protocolVersion": "2024-11-05",
            "capabilities": {},
            "clientInfo": {"name": "dev.sh", "version": "0.1.0"}
        }
    })
    resp = read_response(timeout=10)
    if resp:
        print(f"  Response: {json.dumps(resp, indent=2)[:200]}...")
    else:
        print("  [WARN] No response received")

    # 2. Initialized notification
    print("[2/4] Sending initialized notification...")
    send_request({
        "jsonrpc": "2.0",
        "method": "notifications/initialized",
        "params": {}
    })

    # 3. List tools
    print("[3/4] Sending tools/list request...")
    send_request({
        "jsonrpc": "2.0",
        "id": 2,
        "method": "tools/list",
        "params": {}
    })
    resp = read_response(timeout=10)
    if resp:
        tools = resp.get("result", {}).get("tools", [])
        print(f"  Available tools: {[t['name'] for t in tools]}")
    else:
        print("  [WARN] No response received")

    # 4. Call search_papers
    print(f"[4/4] Calling search_papers with query='{query}'...")
    send_request({
        "jsonrpc": "2.0",
        "id": 3,
        "method": "tools/call",
        "params": {
            "name": "search_papers",
            "arguments": {
                "query": query,
                "max_results": max_results
            }
        }
    })
    resp = read_response(timeout=60)
    if resp:
        if "result" in resp:
            content = resp["result"].get("content", [])
            for item in content:
                if item.get("type") == "text":
                    text = item["text"]
                    try:
                        data = json.loads(text)
                        print(f"  Found {data.get('total_results', 0)} papers")
                        for paper in data.get("papers", [])[:max_results]:
                            print(f"    - {paper.get('title', 'N/A')}")
                    except json.JSONDecodeError:
                        print(f"  Result: {text[:200]}...")
        elif "error" in resp:
            print(f"  Error: {json.dumps(resp['error'], indent=2)}")
    else:
        print("  [WARN] No response received (timeout)")

except Exception as e:
    print(f"\n[ERROR] {e}", file=sys.stderr)
    sys.exit(1)
finally:
    proc.terminate()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
    print(f"\n=== Done (exit code: {proc.returncode}) ===")
PYTHON_SCRIPT
}

case "${1:-help}" in
    search)
        shift
        cmd_search "$@"
        ;;
    help|--help|-h)
        usage
        ;;
    *)
        echo "Unknown subcommand: $1"
        usage
        exit 1
        ;;
esac
