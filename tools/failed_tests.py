# Reads what `dart test --file-reporter json:<file>` wrote and names the tests that failed,
# in the form GitHub shows on the page of a run.
import json
import sys

names, errors, failed = {}, {}, []
for line in open(sys.argv[1], encoding="utf-8"):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("type") == "testStart":
        names[e["test"]["id"]] = e["test"]["name"]
    elif e.get("type") == "error":
        errors.setdefault(e["testID"], str(e.get("error", "")))
    elif e.get("type") == "testDone" and e.get("result") != "success" and not e.get("hidden"):
        failed.append(e["testID"])

for t in failed:
    why = " ".join(errors.get(t, "").split())[:600]
    print(f"::error title=Engine test failed::{names.get(t, t)}: {why}")
print(f"{len(failed)} engine tests failed")
