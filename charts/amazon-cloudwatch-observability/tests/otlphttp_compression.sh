#!/usr/bin/env bash
# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Validates the compression settings of every otlphttp exporter the chart
# renders, in the node agent and cluster-scraper otelConfig: an exporter that
# compresses uses gzip at level 4, and the OTEL Container Insights container
# log exporters keep compression: none with no compression_params. Each case
# renders `helm template` with a different set of features turned on, so
# every otlphttp exporter the chart can render is covered. This test renders
# locally and never connects to a cluster.
#
# Requires python3 with PyYAML.
#
# Run from the repo root:
#     bash charts/amazon-cloudwatch-observability/tests/otlphttp_compression.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHART_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

R='\033[0;31m'
G='\033[0;32m'
Y='\033[1;33m'
N='\033[0m'

pass_count=0
fail_count=0

# ──────────────────────────────────────────────────────────────────────────
# check — render the chart and check every otlphttp exporter.
#
# Arguments:
#   $1   description shown in output
#   $2   space-separated "<agent>:<exporter>" pairs that MUST be rendered
#        with gzip at level 4
#   $3   space-separated "<agent>:<exporter>" pairs that MUST be rendered
#        with compression: none and no compression_params ("" for none)
#   $4+  extra helm arguments
#
# The rendered otlphttp exporters must be exactly the union of $2 and $3, so a
# new otlphttp exporter fails this test until a case lists it.
# ──────────────────────────────────────────────────────────────────────────
check() {
    local desc="$1" gzip="$2" none="$3"
    shift 3

    printf "\n${Y}[Case]${N} %s\n" "$desc"

    local result
    if result=$(python3 - "$CHART_DIR" "$gzip" "$none" "$@" <<'PY' 2>&1
import re, subprocess, sys, yaml

chart, gzip, none, args = sys.argv[1], set(sys.argv[2].split()), set(sys.argv[3].split()), sys.argv[4:]
out = subprocess.run(
    ["helm", "template", chart, "--set", "region=us-west-2",
     "--set", "clusterName=test-cluster", *args],
    check=True, capture_output=True, text=True).stdout

found = {}
for raw in re.split(r"^---\s*$", out, flags=re.M):
    d = yaml.safe_load(raw)
    if not d or d.get("kind") != "AmazonCloudWatchAgent":
        continue
    text = d["spec"].get("otelConfig")
    if not text:
        continue
    for name, exp in (yaml.safe_load(text).get("exporters") or {}).items():
        if name.split("/")[0] == "otlphttp":
            found[f'{d["metadata"]["name"]}:{name}'] = exp or {}

missing = (gzip | none) - set(found)
assert not missing, f"not rendered: {sorted(missing)}"
extra = set(found) - gzip - none
assert not extra, f"rendered but not listed in this case: {sorted(extra)}"
for key in sorted(gzip):
    exp = found[key]
    assert exp.get("compression") == "gzip", f"{key}: compression is {exp.get('compression')!r}, want gzip"
    assert exp.get("compression_params") == {"level": 4}, \
        f"{key}: compression_params is {exp.get('compression_params')!r}, want {{'level': 4}}"
for key in sorted(none):
    exp = found[key]
    assert exp.get("compression") == "none", f"{key}: compression is {exp.get('compression')!r}, want none"
    assert "compression_params" not in exp, f"{key}: has compression_params {exp['compression_params']!r}"
PY
    ); then
        echo -e "  ${G}PASS${N}"
        pass_count=$((pass_count + 1))
    else
        echo -e "  ${R}FAIL${N}: $(tail -1 <<< "$result")"
        fail_count=$((fail_count + 1))
    fi
}

A=cloudwatch-agent
S=cloudwatch-agent-cluster-scraper
OTLP="$A:otlphttp/cw_k8s_ci_v0_metrics_dest $A:otlphttp/cw_k8s_otlp_traces $A:otlphttp/cw_k8s_otlp_logs $A:otlphttp/cw_k8s_otlp_profiles"
CI_LOGS="$A:otlphttp/cw_k8s_ci_v0_app_logs_dest $A:otlphttp/cw_k8s_ci_v0_node_logs_dest"
PROM="$A:otlphttp/cw_k8s_ci_v0_prometheuscr $S:otlphttp/cw_k8s_ci_v0_prometheuscr"

check "defaults: OTLP endpoint exporters use gzip level 4" \
    "$OTLP" ""

check "OTLP profiles off: the profiles exporter is not rendered" \
    "$A:otlphttp/cw_k8s_ci_v0_metrics_dest $A:otlphttp/cw_k8s_otlp_traces $A:otlphttp/cw_k8s_otlp_logs" "" \
    --set otlp.profiles.enabled=false

check "OTEL Container Insights: metrics exporters gzip level 4, container log exporters unchanged" \
    "$OTLP $S:otlphttp/cw_k8s_ci_v0_cwotel" "$CI_LOGS" \
    --set otelContainerInsights.enabled=true

check "OTEL Container Insights and Prometheus monitor: every compressing exporter uses gzip level 4" \
    "$OTLP $S:otlphttp/cw_k8s_ci_v0_cwotel $PROM" "$CI_LOGS" \
    --set otelContainerInsights.enabled=true --set otelPrometheusMonitor.enabled=true

check "OTEL Container Insights without logs, OTLP endpoint off" \
    "$A:otlphttp/cw_k8s_ci_v0_metrics_dest $S:otlphttp/cw_k8s_ci_v0_cwotel" "" \
    --set otelContainerInsights.enabled=true --set otelContainerInsights.logs.enabled=false --set otlp.enabled=false

check "custom CloudWatch endpoints keep gzip level 4" \
    "$OTLP $S:otlphttp/cw_k8s_ci_v0_cwotel" "$CI_LOGS" \
    --set otelContainerInsights.enabled=true \
    --set otelContainerInsights.cloudwatchMetricsEndpoint=https://metrics.example.com \
    --set otelContainerInsights.cloudwatchLogsEndpoint=https://logs.example.com

printf "\n%d passed, %d failed\n" "$pass_count" "$fail_count"
[[ "$fail_count" -eq 0 ]]
