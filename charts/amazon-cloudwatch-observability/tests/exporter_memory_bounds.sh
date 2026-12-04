#!/usr/bin/env bash
# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Validates the memory bounds of every otlphttp exporter the chart renders, by
# rendering `helm template` across feature combinations and checking each
# agent's otelConfig:
#   - every otlphttp exporter bounds its sending queue in bytes
#     (sending_queue.sizer: bytes, a positive byte queue_size) and sets
#     write_buffer_size: 65536;
#   - each exporter's queue_size is the cap pinned in CAPS below, and every
#     exporter the chart can render has an entry there;
#   - an exporter's queue holds at least one request of its byte split;
#   - the existing num_consumers settings are kept;
#   - the sum of the caps on one agent stays within BUDGET.
# This test renders locally and never connects to a cluster.
#
# Requires python3 with PyYAML.
#
# Run from the repo root:
#     bash charts/amazon-cloudwatch-observability/tests/exporter_memory_bounds.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHART_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

R='\033[0;31m'
G='\033[0;32m'
Y='\033[1;33m'
N='\033[0m'

printf "${Y}[Case]${N} %s\n" "otlphttp exporter sending queues are byte-bounded across feature combinations"

if python3 - "$CHART_DIR" <<'PY'
import re, subprocess, sys, yaml

CHART = sys.argv[1]
MiB = 1024 * 1024
NODE, SCRAPER = "cloudwatch-agent", "cloudwatch-agent-cluster-scraper"

# The byte cap of each exporter's queue, as the protobuf size of the requests
# it holds (queued and in flight). Requests are held in memory as pdata,
# which measured about twice their protobuf size, so the caps on one agent
# are kept within a quarter of the node agent's default 512Mi memory limit.
CAPS = {
    (NODE, "otlphttp/cw_k8s_ci_v0_metrics_dest"): 16 * MiB,
    (NODE, "otlphttp/cw_k8s_ci_v0_prometheuscr"): 16 * MiB,
    (NODE, "otlphttp/cw_k8s_ci_v0_app_logs_dest"): 32 * MiB,
    (NODE, "otlphttp/cw_k8s_ci_v0_node_logs_dest"): 8 * MiB,
    (NODE, "otlphttp/cw_k8s_otlp_traces"): 16 * MiB,
    (NODE, "otlphttp/cw_k8s_otlp_logs"): 16 * MiB,
    (NODE, "otlphttp/cw_k8s_otlp_profiles"): 8 * MiB,
    (SCRAPER, "otlphttp/cw_k8s_ci_v0_cwotel"): 16 * MiB,
    (SCRAPER, "otlphttp/cw_k8s_ci_v0_prometheuscr"): 16 * MiB,
}
BUDGET = 128 * MiB
WRITE_BUFFER = 65536
# Consumer counts the queues had before they were byte-bounded.
CONSUMERS = {
    "otlphttp/cw_k8s_ci_v0_app_logs_dest": 10,
    "otlphttp/cw_k8s_ci_v0_node_logs_dest": 10,
}

CI = ["--set", "otelContainerInsights.enabled=true"]
MON = ["--set", "otelPrometheusMonitor.enabled=true"]
COMBOS = {
    "defaults": [],
    "OTLP off": ["--set", "otlp.enabled=false"],
    "OTLP without profiles or span metrics": ["--set", "otlp.profiles.enabled=false",
                                              "--set", "otlp.spanMetrics.enabled=false"],
    "Container Insights": CI,
    "Container Insights without logs, OTLP off": CI + ["--set", "otelContainerInsights.logs.enabled=false",
                                                       "--set", "otlp.enabled=false"],
    "Prometheus monitor only": MON + ["--set", "otlp.enabled=false"],
    "Prometheus monitor and OTLP": MON,
    "everything on": CI + MON,
}

def render(args):
    out = subprocess.run(
        ["helm", "template", CHART, "--set", "region=us-west-2",
         "--set", "clusterName=test-cluster", *args],
        check=True, capture_output=True, text=True).stdout
    agents = {}
    for raw in re.split(r"^---\s*$", out, flags=re.M):
        d = yaml.safe_load(raw)
        if not d or d.get("kind") != "AmazonCloudWatchAgent":
            continue
        text = d["spec"].get("otelConfig")
        agents[d["metadata"]["name"]] = yaml.safe_load(text) if text else {}
    return agents

errors, seen, sums = [], set(), {}
for combo, args in COMBOS.items():
    for agent, cfg in render(args).items():
        total = 0
        for name, e in ((cfg or {}).get("exporters") or {}).items():
            if name.split("/")[0] != "otlphttp":
                continue
            where = "%s: %s %s" % (combo, agent, name)
            seen.add((agent, name))
            q = e.get("sending_queue") or {}
            size = q.get("queue_size")
            if q.get("sizer") != "bytes":
                errors.append("%s: sending_queue.sizer is %r, want bytes" % (where, q.get("sizer")))
            if not isinstance(size, int) or isinstance(size, bool) or size <= 0:
                errors.append("%s: queue_size %r is not a positive byte count" % (where, size))
                continue
            if (agent, name) not in CAPS:
                errors.append("%s: no cap pinned in CAPS" % where)
            elif size != CAPS[(agent, name)]:
                errors.append("%s: queue_size %d, want %d" % (where, size, CAPS[(agent, name)]))
            split = (q.get("batch") or {}).get("max_size", 0)
            if split > size:
                errors.append("%s: batch.max_size %d exceeds queue_size %d" % (where, split, size))
            if name in CONSUMERS and q.get("num_consumers") != CONSUMERS[name]:
                errors.append("%s: num_consumers %r, want %d" % (where, q.get("num_consumers"), CONSUMERS[name]))
            if e.get("write_buffer_size") != WRITE_BUFFER:
                errors.append("%s: write_buffer_size %r, want %d" % (where, e.get("write_buffer_size"), WRITE_BUFFER))
            total += size
        sums[(combo, agent)] = total
        if total > BUDGET:
            errors.append("%s: %s queue caps sum to %d MiB, over the %d MiB budget"
                          % (combo, agent, total // MiB, BUDGET // MiB))

for key in sorted(set(CAPS) - seen):
    errors.append("%s %s: pinned in CAPS but rendered by no combination" % key)

for (combo, agent), total in sorted(sums.items()):
    print("    %-45s %-44s %4d MiB" % (combo, agent, total // MiB))
if errors:
    print("\n".join(errors))
    sys.exit(1)
PY
then
    echo -e "  ${G}PASS${N}"
else
    echo -e "  ${R}FAIL${N}"
    exit 1
fi
