#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'if [ -n "${mock:-}" ]; then kill "$mock" 2>/dev/null || true; wait "$mock" 2>/dev/null || true; fi; rm -rf "$work"' EXIT
xcrun swiftc -parse-as-library -default-isolation MainActor "Agentic SwiftPM"/{Project,Provider,Workspace,Conversations,TaskQueue,Library,Recovery,Starters,Pictures,Apple}.swift Tests/Checks.swift -o "$work/checks"
python3 Tests/Mock.py "$work/port" &
mock=$!
for i in {1..100}; do
  if [ -s "$work/port" ]; then break; fi
  sleep 0.05
done
"$work/checks" "$(cat "$work/port")"
