#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'kill $(jobs -p) 2>/dev/null || true; wait 2>/dev/null || true; rm -rf "$work"' EXIT
xcrun swiftc -parse-as-library -default-isolation MainActor "Agentic SwiftPM"/{Project,VersionStore,Versions,Provider,Workspace,PlanReply,Conversations,TaskQueue,Library,Recovery,Starters,Pictures,Apple,RemoteModel,ChatGPT,Responses}.swift Tests/{Checks,ChatGPTChecks}.swift -o "$work/checks"
# The parts share nothing, so each gets its own server and they run together.
part() {
  python3 Tests/Mock.py "$work/port-$1" &
  local mock=$! result=0
  for i in {1..100}; do
    if [ -s "$work/port-$1" ]; then break; fi
    sleep 0.05
  done
  "$work/checks" "$(cat "$work/port-$1")" "$1" >"$work/log-$1" 2>&1 || result=$?
  kill "$mock" 2>/dev/null || true
  return $result
}
part main & main=$!
part chatgpt & chatgpt=$!
failed=0
wait "$main" || failed=1
wait "$chatgpt" || failed=1
cat "$work/log-main" "$work/log-chatgpt"
exit $failed
