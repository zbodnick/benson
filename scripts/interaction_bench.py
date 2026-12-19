"""Collect opt-in, content-free Benson timings from stderr and summarize JSONL."""

import argparse
from collections import Counter, defaultdict
import json
import math
import os
import subprocess
import sys


def capture(binary):
    # Never tee other stderr or stdout (they may contain user content).
    with subprocess.Popen([binary], env={**os.environ, "BENSON_TIMINGS": "1"},
                          stderr=subprocess.PIPE, stdout=subprocess.DEVNULL) as process:
        for line in process.stderr:
            if line.startswith(b"BENSON_TIMING "):
                record = json.loads(line.split(b" ", 1)[1])
                if record["version"] == 1:
                    print(json.dumps(record, separators=(",", ":")), flush=True)
        return process.wait()


def distribution(values):
    values = sorted(values)
    return {"n": len(values),
            "p50": values[math.ceil(len(values) * .5) - 1],
            "p95": values[math.ceil(len(values) * .95) - 1]}


def summarize(rows):
    groups = defaultdict(list)
    for row in rows:
        if row["version"] != 1:
            raise ValueError("Unsupported timing version")
        groups[row["source"]].append(row)
    result = {}
    for source, runs in groups.items():
        metrics = defaultdict(list)
        counts, stages = Counter(), Counter()
        costs = []
        for row in runs:
            counts.update(row["counts"])
            stages.update(row["stagesRun"])
            if "reportedUSD" in row:
                costs.append(row["reportedUSD"])
            for key, value in row["stagesMs"].items():
                metrics["stage." + key].append(value)
            for key in ("elapsedMs", "firstAttemptMs", "lastVerifiedEditMs", "lastObservedEffectMs",
                        "endpointToCommitMs", "commitToReadyMs", "stopToDrainMs"):
                if key not in row:
                    continue
                metrics[key].append(row[key])
                if key in ("firstAttemptMs", "lastVerifiedEditMs", "lastObservedEffectMs", "elapsedMs") and \
                        "endpointToCommitMs" in row and "commitToReadyMs" in row:
                    metrics["fromSpeechEnd." + key].append(
                        row["endpointToCommitMs"] + row["commitToReadyMs"] + row[key])
            if "reportedPlannerMs" in row:
                metrics["reportedPlannerMs"].append(row["reportedPlannerMs"])
        result[source] = {"n": len(runs), "end": dict(Counter(r["end"] for r in runs)),
                          "totals": dict(counts), "stagesRun": dict(stages),
                          "reportedUSD": sum(costs) if costs else None, "costSamples": len(costs),
                          "ms": {k: distribution(v) for k, v in metrics.items()}}
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(required=True, dest="action")
    actions.add_parser("capture").add_argument("binary")
    actions.add_parser("report").add_argument("files", nargs="+")
    args = parser.parse_args()
    if args.action == "capture":
        return capture(args.binary)
    for path in args.files:
        with open(path, encoding="utf-8") as stream:
            print(json.dumps({path: summarize(json.loads(line) for line in stream if line.strip())},
                             sort_keys=True, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
