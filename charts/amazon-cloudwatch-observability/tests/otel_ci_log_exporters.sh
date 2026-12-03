#!/usr/bin/env bash
# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Validates the OTEL Container Insights log exporters
# (otlphttp/cw_k8s_ci_v0_app_logs_dest, otlphttp/cw_k8s_ci_v0_node_logs_dest)
# by rendering `helm template` and checking their send queue and HTTP client
# settings in the node agent's otelConfig. This test renders locally and never
# connects to a cluster.
#
# Requires python3 with PyYAML.
#
# Run from the repo root:
#     bash charts/amazon-cloudwatch-observability/tests/otel_ci_log_exporters.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHART_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

# Colors for readable output.
R='\033[0;31m'
G='\033[0;32m'
Y='\033[1;33m'
N='\033[0m'

pass_count=0
fail_count=0

# ──────────────────────────────────────────────────────────────────────────
# check — run python assertions against the rendered chart.
#
# Arguments:
#   $1   description shown in output
#   $2   python assertions
#   $3+  extra helm arguments
#
# The assertions run with:
#   agents     {name: parsed otelConfig or None} per AmazonCloudWatchAgent
#   values     the chart's parsed values.yaml
#   AGENT      "cloudwatch-agent", the node agent
#   EXPORTERS  the two log exporter names
#   expect(cfg, endpoint)
#              asserts both exporters' settings and endpoint
# ──────────────────────────────────────────────────────────────────────────
check() {
    local desc="$1" assertions="$2"
    shift 2

    printf "\n${Y}[Case]${N} %s\n" "$desc"

    local result
    if result=$(python3 - "$CHART_DIR" "$assertions" "$@" <<'PY' 2>&1
import re, subprocess, sys, yaml

CHART = sys.argv[1]
AGENT = "cloudwatch-agent"
EXPORTERS = ["otlphttp/cw_k8s_ci_v0_app_logs_dest", "otlphttp/cw_k8s_ci_v0_node_logs_dest"]

out = subprocess.run(
    ["helm", "template", CHART, "--set", "region=us-west-2",
     "--set", "clusterName=test-cluster", *sys.argv[3:]],
    check=True, capture_output=True, text=True).stdout
agents = {}
for raw in re.split(r"^---\s*$", out, flags=re.M):
    d = yaml.safe_load(raw)
    if not d or d.get("kind") != "AmazonCloudWatchAgent":
        continue
    text = d["spec"].get("otelConfig")
    agents[d["metadata"]["name"]] = yaml.safe_load(text) if text else None

with open(CHART + "/values.yaml") as f:
    values = yaml.safe_load(f)

def expect(cfg, endpoint):
    for name in EXPORTERS:
        e = cfg["exporters"][name]
        assert e["endpoint"] == endpoint, (name, e["endpoint"])
        assert e["sending_queue"] == {"queue_size": 500, "num_consumers": 32}, (name, e["sending_queue"])
        assert "max_idle_conns_per_host" not in e, (name, e["max_idle_conns_per_host"])
        assert "keepalive" not in e, (name, e["keepalive"])
    pipes = cfg["service"]["pipelines"]
    assert pipes["logs/cw_k8s_ci_v0_app"]["exporters"] == [EXPORTERS[0]], pipes["logs/cw_k8s_ci_v0_app"]["exporters"]
    assert pipes["logs/cw_k8s_ci_v0_node"]["exporters"] == [EXPORTERS[1]], pipes["logs/cw_k8s_ci_v0_node"]["exporters"]

exec(sys.argv[2])
PY
    ); then
        echo -e "  ${G}PASS${N}"
        pass_count=$((pass_count + 1))
    else
        echo -e "  ${R}FAIL${N}: $(tail -1 <<< "$result")"
        fail_count=$((fail_count + 1))
    fi
}

echo "=== OTEL Container Insights log exporters ==="
echo "Chart: $CHART_DIR"

check "Both log exporters: 32 consumers, 500-request queue" '
expect(agents[AGENT], "https://logs.us-west-2.amazonaws.com:443")
' --set otelContainerInsights.enabled=true

check "Same settings with a custom CloudWatch Logs endpoint" '
expect(agents[AGENT], "https://logs.example.com:443")
' --set otelContainerInsights.enabled=true --set otelContainerInsights.cloudwatchLogsEndpoint=https://logs.example.com:443

check "Same settings in a region with an endpoint override" '
expect(agents[AGENT], "https://logs.us-iso-east-1.c2s.ic.gov:443")
' --set otelContainerInsights.enabled=true --set region=us-iso-east-1

check "No log exporters with OTEL Container Insights logs off" '
cfg = agents[AGENT]
for name in EXPORTERS:
    assert name not in cfg.get("exporters", {}), name
' --set otelContainerInsights.enabled=true --set otelContainerInsights.logs.enabled=false

check "No log exporters on the cluster scraper" '
cfg = agents.get("cloudwatch-agent-cluster-scraper") or {}
for name in EXPORTERS:
    assert name not in (cfg.get("exporters") or {}), name
' --set otelContainerInsights.enabled=true

# ──────────────────────────────────────────────────────────────────────────
# Summary.
# ──────────────────────────────────────────────────────────────────────────
total=$((pass_count + fail_count))
echo ""
echo "=== Summary ==="
if [[ $fail_count -eq 0 ]]; then
    echo -e "${G}All $total cases passed.${N}"
    exit 0
else
    echo -e "${R}$fail_count of $total cases failed.${N}"
    exit 1
fi
