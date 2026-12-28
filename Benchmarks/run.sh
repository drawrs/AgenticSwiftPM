#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
source Tests/dependencies.sh
xcrun swiftc "${zip_flags[@]}" -parse-as-library -default-isolation MainActor -D TOKEN_BENCHMARK \
  "Agentic SwiftPM"/Core/*/*.swift \
  Benchmarks/TokenReplay.swift -o "$work/replay"
for run in 1 2; do
  "$work/replay" > "$work/$run.csv"
done
diff -u "$work/1.csv" "$work/2.csv" >&2
python3 Benchmarks/summary.py --include-apple-batches --plan-comparison < "$work/1.csv" >&2
cat "$work/1.csv"
