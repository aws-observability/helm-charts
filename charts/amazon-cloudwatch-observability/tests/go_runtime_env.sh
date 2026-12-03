#!/usr/bin/env bash
# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Pins GOMEMLIMIT and GOGC on the Linux agent CRs: with a memory limit, GOMEMLIMIT is 80% of it in MiB (rounded down)
# and GOGC is 50; without one, neither is set; a variable in the agent's env is kept as the user set it and not
# duplicated; a limit the chart cannot parse fails the render. The Windows agent CRs get neither. Template-level.
#
# Run from anywhere:
#     bash charts/amazon-cloudwatch-observability/tests/go_runtime_env.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHART_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
HELM="${HELM:-helm}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

render() {
    local out="$1"; shift
    "$HELM" template "$CHART_DIR" -n amazon-cloudwatch --set region=us-west-2 --set clusterName=test-cluster "$@" > "$out"
}

render "${TMP_DIR}/default.yaml"
render "${TMP_DIR}/1Gi.yaml" --set agent.resources.limits.memory=1Gi
render "${TMP_DIR}/1G.yaml" --set agent.resources.limits.memory=1G
render "${TMP_DIR}/1.5Gi.yaml" --set agent.resources.limits.memory=1.5Gi
render "${TMP_DIR}/2Ti.yaml" --set agent.resources.limits.memory=2Ti
render "${TMP_DIR}/1T.yaml" --set agent.resources.limits.memory=1T
render "${TMP_DIR}/524288Ki.yaml" --set agent.resources.limits.memory=524288Ki
render "${TMP_DIR}/500000k.yaml" --set agent.resources.limits.memory=500000k
render "${TMP_DIR}/500000K.yaml" --set agent.resources.limits.memory=500000K
render "${TMP_DIR}/512M.yaml" --set agent.resources.limits.memory=512M
render "${TMP_DIR}/bytes-int.yaml" --set agent.resources.limits.memory=536870912
render "${TMP_DIR}/bytes-str.yaml" --set-string agent.resources.limits.memory=536870912
render "${TMP_DIR}/bytes-json.yaml" --set-json 'agent.resources.limits={"memory":536870912}'
render "${TMP_DIR}/tiny.yaml" --set agent.resources.limits.memory=1Ki
render "${TMP_DIR}/no-limit.yaml" --set agent.resources.limits.memory=null
render "${TMP_DIR}/no-limits.yaml" --set agent.resources.limits=null
render "${TMP_DIR}/zero.yaml" --set agent.resources.limits.memory=0
render "${TMP_DIR}/user-gogc.yaml" --set-json 'agent.env=[{"name":"GOGC","value":"100"}]'
render "${TMP_DIR}/user-memlimit.yaml" --set-json 'agent.env=[{"name":"GOMEMLIMIT","value":"300MiB"}]'
render "${TMP_DIR}/user-both.yaml" --set-json 'agent.env=[{"name":"GOMEMLIMIT","value":"300MiB"},{"name":"OTHER","value":"x"},{"name":"GOGC","value":"off"}]'
# A per-agent limit and env in agents[] override agent.
render "${TMP_DIR}/agents.yaml" --set-json 'agents=[{"name":"cloudwatch-agent"},{"name":"big","mode":"deployment","resources":{"limits":{"memory":"2Gi"}}},{"name":"nolimit","mode":"deployment","resources":{"limits":{"memory":null}}},{"name":"usergc","mode":"deployment","env":[{"name":"GOGC","valueFrom":{"configMapKeyRef":{"name":"gc","key":"gogc"}}}]}]'

python3 - "${TMP_DIR}" <<'PY'
import os
import sys

import yaml

tmp = sys.argv[1]
fails = 0


def check(label, cond):
    global fails
    print(("  PASS: " if cond else "  FAIL: ") + label)
    if not cond:
        fails += 1


def agents(name):
    with open(os.path.join(tmp, name + ".yaml")) as f:
        return {d["metadata"]["name"]: d for d in yaml.safe_load_all(f)
                if d and d.get("kind") == "AmazonCloudWatchAgent"}


def go_env(cr):
    return [e for e in cr["spec"].get("env", []) if e.get("name") in ("GOMEMLIMIT", "GOGC")]


def chart_set(cr, memlimit):
    return go_env(cr) == [{"name": "GOMEMLIMIT", "value": memlimit}, {"name": "GOGC", "value": "50"}]


crs = agents("default")
check("default 512Mi limit -> GOMEMLIMIT 409MiB and GOGC 50", chart_set(crs["cloudwatch-agent"], "409MiB"))
for win in ("cloudwatch-agent-windows", "cloudwatch-agent-windows-container-insights"):
    check(f"{win} gets neither variable", win in crs and go_env(crs[win]) == [])

for name, want in [("1Gi", "819MiB"), ("1G", "762MiB"), ("1.5Gi", "1228MiB"), ("2Ti", "1677721MiB"),
                   ("1T", "762939MiB"), ("524288Ki", "409MiB"), ("500000k", "381MiB"), ("500000K", "381MiB"),
                   ("512M", "390MiB"), ("bytes-int", "409MiB"), ("bytes-str", "409MiB"), ("bytes-json", "409MiB"),
                   ("tiny", "819B")]:
    check(f"limit {name} -> GOMEMLIMIT {want}", chart_set(agents(name)["cloudwatch-agent"], want))

for name in ("no-limit", "no-limits", "zero"):
    check(f"{name} -> neither variable", go_env(agents(name)["cloudwatch-agent"]) == [])

check("user GOGC kept, not duplicated; GOMEMLIMIT still set",
      go_env(agents("user-gogc")["cloudwatch-agent"]) == [{"name": "GOMEMLIMIT", "value": "409MiB"}, {"name": "GOGC", "value": "100"}])
check("user GOMEMLIMIT kept, not duplicated; GOGC still set",
      go_env(agents("user-memlimit")["cloudwatch-agent"]) == [{"name": "GOGC", "value": "50"}, {"name": "GOMEMLIMIT", "value": "300MiB"}])
check("user GOMEMLIMIT and GOGC both kept, chart adds neither",
      go_env(agents("user-both")["cloudwatch-agent"]) == [{"name": "GOMEMLIMIT", "value": "300MiB"}, {"name": "GOGC", "value": "off"}])

crs = agents("agents")
check("agents[] node agent inherits agent's 512Mi -> 409MiB", chart_set(crs["cloudwatch-agent"], "409MiB"))
check("agents[] entry limit 2Gi -> 1638MiB", chart_set(crs["big"], "1638MiB"))
check("agents[] entry with memory limit removed -> neither", go_env(crs["nolimit"]) == [])
check("agents[] entry GOGC from valueFrom kept, not duplicated",
      [e["name"] for e in go_env(crs["usergc"])] == ["GOMEMLIMIT", "GOGC"] and "valueFrom" in go_env(crs["usergc"])[1])

for name, cr in agents("default").items():
    names = [e["name"] for e in cr["spec"].get("env", [])]
    check(f"{name} has no duplicate env names", len(names) == len(set(names)))

sys.exit(1 if fails else 0)
PY

fails=0
expect_fail() {
    if render "${TMP_DIR}/fail.yaml" --set-string "agent.resources.limits.memory=$1" 2> "${TMP_DIR}/err" \
        || ! grep -q "resources.limits.memory of agent cloudwatch-agent is \"$1\": the chart derives GOMEMLIMIT" "${TMP_DIR}/err"; then
        echo "  FAIL: expected a render failure for limit '$1'"; fails=$((fails + 1))
    else echo "  PASS: rejects limit '$1'"; fi
}
for q in 512mb 512MB 1e9 512m 1Pi 1Ei 512Mi- " 512Mi" Mi 512.Mi; do
    expect_fail "$q"
done
# Negative numbers fail too.
if render "${TMP_DIR}/fail.yaml" --set agent.resources.limits.memory=-5 2> "${TMP_DIR}/err" || ! grep -q "must not be negative" "${TMP_DIR}/err"; then
    echo "  FAIL: expected a render failure for a negative limit"; fails=$((fails + 1))
else echo "  PASS: rejects a negative limit"; fi
exit "$fails"
