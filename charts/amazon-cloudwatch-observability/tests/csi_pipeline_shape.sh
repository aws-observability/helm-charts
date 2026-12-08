#!/usr/bin/env bash
# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Pins the volume grouping of the EBS CSI and LIS CSI branches of the OTEL
# Container Insights node pipeline.
#
# The Prometheus receiver emits one resource per scrape, with instance_id and
# volume_id on the datapoints. Copying them to that shared resource lets the
# last volume win, so groupbyattrs must split the scrape into one resource per
# volume before any processor copies a datapoint attribute to the resource.
#
# Assertions run on the parsed otelConfig (PyYAML), not on rendered text.
# This is a template-level test -- it renders locally and never touches a cluster.
#
# Run from anywhere:
#     bash charts/amazon-cloudwatch-observability/tests/csi_pipeline_shape.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHART_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
HELM="${HELM:-helm}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

"$HELM" template "$CHART_DIR" \
    --set region=us-west-2 \
    --set clusterName=test-cluster \
    --set otelContainerInsights.enabled=true > "${TMP_DIR}/default.yaml"

python3 - "${TMP_DIR}/default.yaml" <<'PY'
import re
import sys

import yaml

GREEN, RED, YELLOW, RESET = "\033[0;32m", "\033[0;31m", "\033[1;33m", "\033[0m"
passed = failed = 0


def check(desc, ok):
    global passed, failed
    if ok:
        print(f"  {GREEN}PASS{RESET}: {desc}")
        passed += 1
    else:
        print(f"  {RED}FAIL{RESET}: {desc}")
        failed += 1
    return ok


def otel_config(path, agent):
    """otelConfig of the named AmazonCloudWatchAgent CR, parsed."""
    with open(path) as f:
        for doc in yaml.safe_load_all(f):
            if (doc or {}).get("kind") == "AmazonCloudWatchAgent" and \
                    doc["metadata"]["name"] == agent:
                return yaml.safe_load(doc["spec"].get("otelConfig") or "{}") or {}
    return {}


# A resource write whose value is a datapoint attribute.
DATAPOINT_COPY = re.compile(r'set\(resource\.attributes\["[^"]*"\],\s*attributes\[')


def copies_datapoint_attribute(processor):
    groups = (processor.get("metric_statements") or []) if isinstance(processor, dict) else []
    return any(DATAPOINT_COPY.search(stmt) for g in groups if g.get("context") != "resource"
               for stmt in g.get("statements") or [])


cfg = otel_config(sys.argv[1], "cloudwatch-agent")
processors = cfg.get("processors") or {}
pipelines = (cfg.get("service") or {}).get("pipelines") or {}

for name in ("ebs_csi", "lis_csi"):
    pipeline = f"metrics/cw_k8s_ci_v0_{name}_node"
    groupby = f"groupbyattrs/cw_k8s_ci_v0_{name}"
    chain = (pipelines.get(pipeline) or {}).get("processors") or []
    print(f"\n{YELLOW}[{pipeline}]{RESET}")

    check(f"{groupby} groups on exactly instance_id and volume_id",
          ((processors.get(groupby) or {}).get("keys") or []) == ["instance_id", "volume_id"])
    copies = [i for i, p in enumerate(chain) if copies_datapoint_attribute(processors.get(p))]
    check(f"{groupby} runs once, before every processor that copies a datapoint attribute to the resource",
          chain.count(groupby) == 1 and chain.index(groupby) < min(copies, default=len(chain)))

total = passed + failed
print("\n=== Summary ===")
if failed:
    print(f"{RED}{failed} of {total} checks failed.{RESET}")
    sys.exit(1)
print(f"{GREEN}All {total} checks passed.{RESET}")
PY
