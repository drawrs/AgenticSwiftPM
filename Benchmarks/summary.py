"""Validate a replay CSV and print workflow totals in Markdown."""
import csv
import sys

providers = ["Device", "Cloud", "ChatGPT", "Go", "Advanced"]
workflows = ["Ask", "Small", "Multi", "Plan", "Fix", "Check", "Long", "Batched", "Retry"]
cases = {(p, w) for p in providers for w in workflows if p not in providers[:2] or w not in workflows[-2:]}
totals = {}
steps = {}
for row in csv.DictReader(sys.stdin):
    key = row["provider"], row["workflow"]
    step = steps.get(key, 0) + 1
    total = totals.get(key, 0) + int(row["input_est"]) + int(row["output_est"])
    if (row["observed"] != "pass" or int(row["step"]) != step
            or int(row["cumulative_est"]) != total):
        sys.exit(f"Invalid result for {key} at step {step}")
    totals[key] = total
    steps[key] = step
# The original baseline only simulated paired calls on remote providers.
if "--include-apple-batches" in sys.argv or ("Device", "Batched") in totals:
    cases.update((p, "Batched") for p in providers[:2])
if "--plan-comparison" in sys.argv or ("Device", "LongPlan") in totals:
    workflows.extend(["LongPlanLegacy", "LongPlan"])
    cases.update((p, w) for p in providers for w in workflows[-2:])
if cases != set(totals):
    sys.exit(f"Unexpected or missing cases: {cases.symmetric_difference(totals)}")
print("| Workflow | " + " | ".join(providers) + " |")
print("|---|" + "---:|" * len(providers))
for workflow in workflows:
    print("| " + workflow + " | " + " | ".join(
        str(totals.get((provider, workflow), "—")) for provider in providers) + " |")
