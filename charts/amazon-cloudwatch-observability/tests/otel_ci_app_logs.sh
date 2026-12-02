#!/usr/bin/env bash
# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Pins the operators of the OTEL Container Insights application log receiver
# (filelog/cw_k8s_ci_v0_app):
#
#   1. extract_metadata_from_filepath parses log.file.path into the resource
#      and caches its result per path (cache.size 1024), so the regex runs
#      once per file instead of once per log line.
#   2. Three moves rename pod, namespace and container to k8s.pod.name,
#      k8s.namespace.name and k8s.container.name, followed by the container
#      log parser.
#   3. The regex extracts the expected pod, namespace and container from
#      kubelet log file names, including container names with dashes.
#   4. Only the node agent runs the receiver, and only while
#      otelContainerInsights.logs.enabled is true.
#
# Assertions run on the parsed otelConfig (PyYAML), not on rendered text.
# This is a template-level test -- it renders locally and never touches a cluster.
#
# Run from anywhere:
#     bash charts/amazon-cloudwatch-observability/tests/otel_ci_app_logs.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHART_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
HELM="${HELM:-helm}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

render() {
    local out="$1"; shift
    "$HELM" template "$CHART_DIR" \
        --set region=us-west-2 \
        --set clusterName=test-cluster \
        --set otelContainerInsights.enabled=true \
        "$@" > "$out"
}

render "${TMP_DIR}/logs-on.yaml"
render "${TMP_DIR}/logs-off.yaml" --set otelContainerInsights.logs.enabled=false

python3 - "${TMP_DIR}" <<'PY'
import os
import re
import sys

import yaml

GREEN, RED, YELLOW, RESET = "\033[0;32m", "\033[0;31m", "\033[1;33m", "\033[0m"
passed = failed = 0

NODE_AGENT, SCRAPER = "cloudwatch-agent", "cloudwatch-agent-cluster-scraper"
RECEIVER = "filelog/cw_k8s_ci_v0_app"
HEX64 = "0123456789abcdef" * 4


def configs(name):
    with open(os.path.join(sys.argv[1], name)) as f:
        docs = [d for d in yaml.safe_load_all(f) if d]
    return {
        d["metadata"]["name"]: yaml.safe_load(d["spec"]["otelConfig"])
        for d in docs
        if d.get("kind") == "AmazonCloudWatchAgent" and d["spec"].get("otelConfig")
    }


def case(desc, fn):
    global passed, failed
    print(f"\n{YELLOW}[Case]{RESET} {desc}")
    try:
        fn()
    except AssertionError as e:
        print(f"  {RED}FAIL{RESET}: {e}")
        failed += 1
    else:
        print(f"  {GREEN}PASS{RESET}")
        passed += 1


on, off = configs("logs-on.yaml"), configs("logs-off.yaml")
operators = on[NODE_AGENT]["receivers"][RECEIVER]["operators"]


def path_parser_is_cached():
    p = operators[0]
    assert p["type"] == "regex_parser", p
    assert p["id"] == "extract_metadata_from_filepath", p
    assert p["parse_from"] == 'attributes["log.file.path"]', p
    assert p["parse_to"] == "resource", p
    assert p.get("cache") == {"size": 1024}, f"cache = {p.get('cache')}"


def operator_chain():
    got = [(o["type"], o.get("id"), o.get("from"), o.get("to")) for o in operators]
    want = [
        ("regex_parser", "extract_metadata_from_filepath", None, None),
        ("move", None, "resource.pod", 'resource["k8s.pod.name"]'),
        ("move", None, "resource.namespace", 'resource["k8s.namespace.name"]'),
        ("move", None, "resource.container", 'resource["k8s.container.name"]'),
        ("container_log_parser", "parse_container_log", None, None),
    ]
    assert got == want, got


def regex_extracts_metadata():
    rx = re.compile(operators[0]["regex"])
    samples = {
        f"/var/log/containers/web-7d9f8b6c5d-x2k4p_shop_nginx-{HEX64}.log":
            ("web-7d9f8b6c5d-x2k4p", "shop", "nginx"),
        f"/var/log/containers/job-abc_batch-jobs_log-shipper-sidecar-{HEX64}.log":
            ("job-abc", "batch-jobs", "log-shipper-sidecar"),
    }
    for path, want in samples.items():
        m = rx.match(path)
        assert m, f"no match: {path}"
        got = (m["pod"], m["namespace"], m["container"])
        assert got == want, f"{path}: {got}"
    assert not rx.match("/var/log/containers/not-a-container-log.log")


def node_agent_only():
    assert RECEIVER not in on[SCRAPER].get("receivers", {}), "scraper runs the app log receiver"
    assert RECEIVER not in off[NODE_AGENT].get("receivers", {}), "receiver rendered with logs off"


case("path regex_parser parses into the resource and caches per path", path_parser_is_cached)
case("operator chain renames to k8s.* attributes, then parses the container log", operator_chain)
case("regex extracts pod, namespace and container from kubelet log paths", regex_extracts_metadata)
case("only the node agent runs the receiver, and only with logs enabled", node_agent_only)

print(f"\nPassed: {passed}  Failed: {failed}")
sys.exit(1 if failed else 0)
PY
