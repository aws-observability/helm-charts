#!/usr/bin/env bash
# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Pins the shape of the DCGM exporter on AKS.
#
# AKS has three kinds of NVIDIA GPU node pool, and the exporter has to run on all of them:
#
#   managed       --enable-managed-gpu. AKS installs the driver, the device plugin and its own
#                 dcgm-exporter (a host service on :19400). Nodes carry
#                 kubernetes.azure.com/dcgm-exporter=enabled.
#   driver-only   the default for GPU VM sizes. AKS installs the driver only.
#   bring-your-own --gpu-driver None. The customer installs the driver, for example with the
#                 NVIDIA GPU Operator.
#
# All three carry the same accelerator labels, so one affinity covers them. The properties
# that are easy to break and invisible in the rendered text:
#
#   1. The exporter schedules on AKS at all. The stock affinity allow-lists EC2 instance types,
#      which match no AKS node, so the DaemonSet would never schedule on any pool type.
#   2. The two accelerator labels are ALTERNATIVES. AKS sets kubernetes.azure.com/accelerator
#      and still sets the deprecated bare `accelerator` label on older nodes. They must be two
#      nodeSelectorTerms (ORed), not two expressions in one term (ANDed): ANDed, a node that
#      carries only the new label would match nothing and be silently skipped.
#   3. Nothing is excluded. Every GPU node gets our exporter, so managed pools are not
#      skipped. AKS's own exporter on :19400 is scraped for its profiling fields only (see 7).
#   4. A customer's dcgmExporter.affinity wins on every platform, and every other k8sMode
#      renders the same affinity as before.
#   5. DCGM_FI_PROF_* follow dcgmExporter.profiling: "auto" (the default) leaves them out on AKS
#      only, "enabled" always requests them, "disabled" never does. A managed pool's own exporter
#      holds the GPU's profiling counters, and a second DCGM hostengine that asks for them fails
#      to start, so the AKS default must stay off; driver-only and bring-your-own-driver clusters
#      opt in with "enabled". The rest of the field list is untouched in every case, a boolean is
#      accepted (Helm's `default` would turn false into "auto"), and anything else fails the
#      render instead of silently doing something unintended.
#   6. dcgmExporter.podAnnotations reach the DcgmExporter CR's metadata (the CRD has no
#      pod-annotation field; the operator copies them to the pods) and follow the chart's
#      root-with-component-override rule.
#
#   7. On AKS with profiling left at "auto", the agent scrapes AKS's own exporter on its own
#      node, managed pools only, and keeps ONLY the DCGM_FI_PROF_* fields that this chart's
#      exporter leaves out. Anything else it serves is also served by ours, so keeping it would
#      report each of those series twice. The scrape is off for "enabled" (ours serves them),
#      for "disabled", off AKS, and when the exporter is disabled. It must not stamp this
#      chart's exporter image tag on series it did not produce.
#
# Assertions run on the parsed otelConfig and on the DcgmExporter CR (PyYAML), not on rendered
# text, so they are independent of key order, line folding and string escaping.
#
# This is a template-level test -- it renders locally and never touches a cluster.
# Minikube cannot stand in for it: the node labels are set by AKS, and AKS-mode
# agent pods do not become healthy there.
#
# Run from anywhere:
#     bash charts/amazon-cloudwatch-observability/tests/dcgm_aks_shape.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHART_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
HELM="${HELM:-helm}"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

render() {
    # $1 = k8sMode, $2 = output path, remaining args = extra helm flags
    local mode="$1" out="$2"
    shift 2
    "$HELM" template "$CHART_DIR" \
        --set region=us-west-2 \
        --set clusterName=test-cluster \
        --set otelContainerInsights.enabled=true \
        --set roleArn=arn:aws:iam::111122223333:role/test \
        --set "k8sMode=${mode}" \
        --set dcgmExporter.enabled=true "$@" > "$out"
}

# A customer-supplied affinity, deliberately unlike either platform default.
cat > "${TMP_DIR}/custom-affinity.yaml" <<'YAML'
dcgmExporter:
  affinity:
    nodeAffinity:
      requiredDuringSchedulingIgnoredDuringExecution:
        nodeSelectorTerms:
          - matchExpressions:
              - key: example.com/gpu-pool
                operator: In
                values: ["training"]
YAML

# An explicit empty component map: the chart treats it as an override of the root value.
cat > "${TMP_DIR}/empty-annotations.yaml" <<'YAML'
podAnnotations:
  team: observability
dcgmExporter:
  podAnnotations: {}
YAML

render AKS "${TMP_DIR}/aks.yaml"
render EKS "${TMP_DIR}/eks.yaml"
render ROSA "${TMP_DIR}/rosa.yaml"
render K8S "${TMP_DIR}/k8s.yaml"
render GKE "${TMP_DIR}/gke.yaml"
render AKS "${TMP_DIR}/aks-custom.yaml" -f "${TMP_DIR}/custom-affinity.yaml"
render EKS "${TMP_DIR}/eks-custom.yaml" -f "${TMP_DIR}/custom-affinity.yaml"
render AKS "${TMP_DIR}/aks-off.yaml" --set dcgmExporter.enabled=false
render AKS "${TMP_DIR}/ann-component.yaml" \
    --set 'dcgmExporter.podAnnotations.nvidia\.cdi\.k8s\.io/container\.dcgm-exporter=management.nvidia.com/gpu=all'
render AKS "${TMP_DIR}/ann-root.yaml" --set podAnnotations.team=observability
render AKS "${TMP_DIR}/ann-override.yaml" --set podAnnotations.team=observability \
    --set dcgmExporter.podAnnotations.only=this
render AKS "${TMP_DIR}/ann-empty.yaml" -f "${TMP_DIR}/empty-annotations.yaml"
for mode in AKS EKS; do
    for value in enabled disabled; do
        render "$mode" "${TMP_DIR}/${mode}-prof-${value}.yaml" --set "dcgmExporter.profiling=${value}"
    done
done
render AKS "${TMP_DIR}/aks-prof-true.yaml" --set dcgmExporter.profiling=true
render AKS "${TMP_DIR}/aks-prof-false.yaml" --set dcgmExporter.profiling=false
render AKS "${TMP_DIR}/aks-prof-null.yaml" --set dcgmExporter.profiling=null
render EKS "${TMP_DIR}/eks-prof-false.yaml" --set dcgmExporter.profiling=false
# Invalid values must fail the render, with a message that names the allowed values.
for bad in bogus Enabled 1; do
    if "$HELM" template "$CHART_DIR" --set region=us-west-2 --set clusterName=test-cluster \
        --set otelContainerInsights.enabled=true --set k8sMode=AKS \
        --set roleArn=arn:aws:iam::111122223333:role/test --set dcgmExporter.enabled=true \
        --set "dcgmExporter.profiling=${bad}" > /dev/null 2> "${TMP_DIR}/invalid-${bad}.err"; then
        echo "FAIL: dcgmExporter.profiling=${bad} rendered; it must be rejected" >&2
        exit 1
    fi
done

python3 - "${TMP_DIR}" <<'PY'
import sys

import yaml

TMP = sys.argv[1]
AGENT = "cloudwatch-agent"
PIPELINE = "metrics/cw_k8s_ci_v0_dcgm"
RECEIVER = "prometheus/cw_k8s_ci_v0_dcgm"
NEW_LABEL = "kubernetes.azure.com/accelerator"
OLD_LABEL = "accelerator"
MANAGED_LABEL = "kubernetes.azure.com/dcgm-exporter"
INSTANCE_TYPE = "node.kubernetes.io/instance-type"
COMPUTE_TYPE = "eks.amazonaws.com/compute-type"
CDI_ANNOTATION = "nvidia.cdi.k8s.io/container.dcgm-exporter"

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


def docs(name):
    with open(f"{TMP}/{name}.yaml") as f:
        return [d for d in yaml.safe_load_all(f) if d]


def agent_otel(name):
    """(parsed, raw) otelConfig of the cloudwatch-agent CR."""
    for doc in docs(name):
        if doc.get("kind") == "AmazonCloudWatchAgent" and doc["metadata"]["name"] == AGENT:
            raw = doc["spec"].get("otelConfig") or ""
            return (yaml.safe_load(raw) or {}), raw
    return {}, ""


def dcgm_cr(name):
    for doc in docs(name):
        if doc.get("kind") == "DcgmExporter":
            return doc
    return {}


def terms(cr):
    sel = ((((cr.get("spec") or {}).get("affinity") or {}).get("nodeAffinity") or {})
           .get("requiredDuringSchedulingIgnoredDuringExecution") or {})
    return sel.get("nodeSelectorTerms") or []


def expressions(cr):
    return [e for t in terms(cr) for e in (t.get("matchExpressions") or [])]


def fields(cr):
    return [l.split(",")[0] for l in ((cr.get("spec") or {}).get("metricsConfig") or "").splitlines()
            if l.startswith("DCGM_")]


def affinity(cr):
    return (cr.get("spec") or {}).get("affinity")


# --- k8sMode=AKS -----------------------------------------------------------------
print(f"\n{YELLOW}[k8sMode=AKS, defaults]{RESET}")
cfg, raw = agent_otel("aks")
cr = dcgm_cr("aks")
pipeline = ((cfg.get("service") or {}).get("pipelines") or {}).get(PIPELINE) or {}
# Guards: without these, every assertion below could pass on empty input.
check(f"{AGENT} CR renders an otelConfig", bool(cfg))
check("DcgmExporter CR renders", bool(cr))
check(f"{PIPELINE} renders", bool(pipeline))

t = terms(cr)
check("affinity has exactly two nodeSelectorTerms (ORed), one expression each",
      len(t) == 2 and all(len(x.get("matchExpressions") or []) == 1 for x in t))
by_key = {e["key"]: e for e in expressions(cr)}
check(f"affinity matches {NEW_LABEL} In [nvidia]",
      by_key.get(NEW_LABEL, {}).get("operator") == "In" and by_key[NEW_LABEL].get("values") == ["nvidia"])
check(f"affinity keeps the deprecated `{OLD_LABEL}` label as a fallback",
      by_key.get(OLD_LABEL, {}).get("operator") == "In" and by_key[OLD_LABEL].get("values") == ["nvidia"])
check("the two labels are alternatives, not required together (different terms)",
      len(t) == 2 and {x["matchExpressions"][0]["key"] for x in t} == {NEW_LABEL, OLD_LABEL})
check("affinity does NOT allow-list EC2 instance types", INSTANCE_TYPE not in by_key)
check("affinity has no Fargate term (not an EKS-only concept)", COMPUTE_TYPE not in by_key)
check(f"nothing is excluded: {MANAGED_LABEL} is not referenced (managed pools run our exporter too)",
      MANAGED_LABEL not in by_key and MANAGED_LABEL not in str(affinity(cr)))
check("one receiver feeds the dcgm pipeline: the in-cluster exporter service",
      pipeline.get("receivers") == [RECEIVER])
check("our exporter's pipeline is unchanged by the host scrape (still one in-cluster receiver)",
      pipeline.get("receivers") == [RECEIVER])

aks_fields = fields(cr)
check("profiling fields (DCGM_FI_PROF_*) are dropped on AKS",
      not any(f.startswith("DCGM_FI_PROF_") for f in aks_fields))
check("the three DCGM_EXP_* fields stay (computed by the exporter, not the profiling module)",
      {f for f in aks_fields if f.startswith("DCGM_EXP_")} ==
      {"DCGM_EXP_XID_ERRORS_COUNT", "DCGM_EXP_CLOCK_EVENTS_COUNT", "DCGM_EXP_GPU_HEALTH_STATUS"})
check("the driver version label field stays", "DCGM_FI_DRIVER_VERSION" in aks_fields)

# --- k8sMode=EKS -----------------------------------------------------------------
print(f"\n{YELLOW}[k8sMode=EKS, defaults]{RESET}")
cr_eks = dcgm_cr("eks")
check("DcgmExporter CR renders", bool(cr_eks))
t = terms(cr_eks)
eks_exprs = {e["key"]: e for e in expressions(cr_eks)}
check("affinity is one term (all expressions ANDed), as before", len(t) == 1)
types = eks_exprs.get(INSTANCE_TYPE, {}).get("values") or []
check("affinity allow-lists the EC2 GPU instance types (In)",
      eks_exprs.get(INSTANCE_TYPE, {}).get("operator") == "In" and len(types) >= 100)
check("the allow-list names representative GPU types",
      {"g5.xlarge", "p4d.24xlarge", "p5.48xlarge"} <= set(types))
check("affinity excludes Fargate (eks.amazonaws.com/compute-type NotIn [fargate])",
      eks_exprs.get(COMPUTE_TYPE, {}).get("operator") == "NotIn" and
      eks_exprs[COMPUTE_TYPE].get("values") == ["fargate"])
check("affinity has no AKS accelerator labels", NEW_LABEL not in eks_exprs and OLD_LABEL not in eks_exprs)
eks_fields = fields(cr_eks)
check("all 8 profiling fields are requested", sum(f.startswith("DCGM_FI_PROF_") for f in eks_fields) == 8)
check("AKS differs from EKS by exactly the profiling fields",
      set(eks_fields) - set(aks_fields) == {f for f in eks_fields if f.startswith("DCGM_FI_PROF_")}
      and set(aks_fields) <= set(eks_fields))
cfg_eks, raw_eks = agent_otel("eks")
check("no AKS host scrape appears in EKS mode", "19400" not in raw_eks and "dcgm_host" not in raw_eks)

# --- every other k8sMode renders like EKS ---------------------------------------
for mode in ("rosa", "k8s", "gke"):
    print(f"\n{YELLOW}[k8sMode={mode.upper()}, defaults]{RESET}")
    cr_m = dcgm_cr(mode)
    check("DcgmExporter CR renders", bool(cr_m))
    check("affinity is identical to EKS", affinity(cr_m) == affinity(cr_eks))
    check("metricsConfig is identical to EKS (profiling kept)", fields(cr_m) == eks_fields)

# --- a customer-set affinity wins ----------------------------------------------
custom = {"nodeAffinity": {"requiredDuringSchedulingIgnoredDuringExecution": {"nodeSelectorTerms": [
    {"matchExpressions": [{"key": "example.com/gpu-pool", "operator": "In", "values": ["training"]}]}]}}}
for mode in ("aks", "eks"):
    print(f"\n{YELLOW}[k8sMode={mode.upper()}, customer dcgmExporter.affinity]{RESET}")
    cr_c = dcgm_cr(f"{mode}-custom")
    check("DcgmExporter CR renders", bool(cr_c))
    check("the customer's affinity is used exactly as written", affinity(cr_c) == custom)
    keys = {e["key"] for e in expressions(cr_c)}
    check("none of the platform defaults leaks in",
          not keys & {NEW_LABEL, OLD_LABEL, INSTANCE_TYPE, COMPUTE_TYPE, MANAGED_LABEL})

# --- disabled -------------------------------------------------------------------
print(f"\n{YELLOW}[k8sMode=AKS, dcgmExporter.enabled=false]{RESET}")
cfg_off, raw_off = agent_otel("aks-off")
check(f"{AGENT} CR still renders an otelConfig", bool(cfg_off))
check("no DcgmExporter CR", not dcgm_cr("aks-off"))
check(f"no {PIPELINE} pipeline", PIPELINE not in ((cfg_off.get("service") or {}).get("pipelines") or {}))
check(f"no {RECEIVER} receiver", RECEIVER not in (cfg_off.get("receivers") or {}))

# --- dcgmExporter.podAnnotations -------------------------------------------------
print(f"\n{YELLOW}[dcgmExporter.podAnnotations]{RESET}")


def annotations(name):
    return (dcgm_cr(name).get("metadata") or {}).get("annotations")


check("no annotations by default", annotations("aks") is None)
check("a component value lands on the DcgmExporter CR's metadata",
      annotations("ann-component") == {CDI_ANNOTATION: "management.nvidia.com/gpu=all"})
check("a root podAnnotations value is inherited, like every other component",
      annotations("ann-root") == {"team": "observability"})
check("a component value replaces the root value",
      annotations("ann-override") == {"only": "this"})
check("an explicit empty component map overrides the root value", annotations("ann-empty") is None)
check("annotations do not change the affinity or the field list",
      affinity(dcgm_cr("ann-component")) == affinity(cr) and fields(dcgm_cr("ann-component")) == aks_fields)

# --- dcgmExporter.profiling ------------------------------------------------------
print(f"\n{YELLOW}[dcgmExporter.profiling]{RESET}")
EXP = {"DCGM_EXP_XID_ERRORS_COUNT", "DCGM_EXP_CLOCK_EVENTS_COUNT", "DCGM_EXP_GPU_HEALTH_STATUS"}
prof = lambda fs: [f for f in fs if f.startswith("DCGM_FI_PROF_")]
no_prof_eks = [f for f in eks_fields if not f.startswith("DCGM_FI_PROF_")]

aks_on = fields(dcgm_cr("AKS-prof-enabled"))
check("AKS + enabled requests all 8 profiling fields", len(prof(aks_on)) == 8)
check("AKS + enabled requests exactly the same fields as EKS", aks_on == eks_fields)
check("AKS + enabled keeps the AKS affinity (the switch changes fields, not placement)",
      affinity(dcgm_cr("AKS-prof-enabled")) == affinity(cr))
check("AKS + disabled requests no profiling fields", prof(fields(dcgm_cr("AKS-prof-disabled"))) == [])
check("AKS + auto is the same as disabled (the default stays safe)", aks_fields == fields(dcgm_cr("AKS-prof-disabled")))

check("EKS + enabled is the same as auto (nothing changes off AKS)", fields(dcgm_cr("EKS-prof-enabled")) == eks_fields)
eks_off = fields(dcgm_cr("EKS-prof-disabled"))
check("EKS + disabled requests no profiling fields", prof(eks_off) == [])
check("EKS + disabled is EKS minus exactly the profiling fields", eks_off == no_prof_eks)
check("disabling profiling does not change the EKS affinity", affinity(dcgm_cr("EKS-prof-disabled")) == affinity(cr_eks))

for name in ("AKS-prof-enabled", "AKS-prof-disabled", "EKS-prof-enabled", "EKS-prof-disabled"):
    check(f"{name}: the three DCGM_EXP_* fields are kept", EXP <= set(fields(dcgm_cr(name))))
    check(f"{name}: the driver version label is kept", "DCGM_FI_DRIVER_VERSION" in fields(dcgm_cr(name)))

check("boolean true means enabled", fields(dcgm_cr("aks-prof-true")) == aks_on)
check("boolean false means disabled, not auto (EKS would still request them under auto)",
      prof(fields(dcgm_cr("eks-prof-false"))) == [] and prof(fields(dcgm_cr("aks-prof-false"))) == [])
check("null means auto", fields(dcgm_cr("aks-prof-null")) == aks_fields)
for bad in ("bogus", "Enabled", "1"):
    err = open(f"{TMP}/invalid-{bad}.err").read()
    check(f"profiling={bad} is rejected with a message naming the allowed values",
          "dcgmExporter.profiling must be auto, enabled or disabled" in err and bad in err)

# --- the profiling-only scrape of AKS's own exporter --------------------------------
print(f"\n{YELLOW}[AKS profiling scrape: k8sMode=AKS, profiling=auto]{RESET}")
HOST_RECEIVER = "prometheus/cw_k8s_ci_v0_dcgm_host"
HOST_PIPELINE = "metrics/cw_k8s_ci_v0_dcgm_host"
HOST_FILTER = "filter/cw_k8s_ci_v0_dcgm_host"
HOST_SCOPE = "transform/cw_k8s_ci_v0_set_scope_dcgm_host"
import re

job = (((cfg.get("receivers") or {}).get(HOST_RECEIVER) or {}).get("config") or {}).get("scrape_configs") or [{}]
job = job[0]
check(f"{HOST_RECEIVER} renders", bool(job))
check("the job discovers nodes (role: node)", job.get("kubernetes_sd_configs") == [{"role": "node"}])
rules = job.get("relabel_configs") or []
own = [r for r in rules if r.get("source_labels") == ["__meta_kubernetes_node_name"]]
check("it keeps only this agent's own node (otherwise every agent scrapes every node)",
      len(own) == 1 and own[0].get("action") == "keep" and own[0].get("regex") == "${env:K8S_NODE_NAME}")
managed = [r for r in rules if r.get("source_labels") == ["__meta_kubernetes_node_label_kubernetes_azure_com_dcgm_exporter"]]
check("it keeps only managed-pool nodes (the only ones that run AKS's exporter)",
      len(managed) == 1 and managed[0].get("action") == "keep" and managed[0].get("regex") == "enabled")
addr = [r for r in rules if r.get("target_label") == "__address__"]
check("it targets this node's address on :19400", len(addr) == 1 and addr[0].get("replacement") == "${env:HOST_IP}:19400")
check("it is plain HTTP (AKS's exporter has no TLS)", job.get("scheme", "http") == "http" and not job.get("tls_config"))

host_pl = ((cfg.get("service") or {}).get("pipelines") or {}).get(HOST_PIPELINE) or {}
check(f"{HOST_PIPELINE} renders", bool(host_pl))
check("the pipeline reads only the host receiver", host_pl.get("receivers") == [HOST_RECEIVER])
for kind, wanted, defined in (("processor", host_pl.get("processors") or [], cfg.get("processors") or {}),
                              ("exporter", host_pl.get("exporters") or [], cfg.get("exporters") or {})):
    undefined = [n for n in wanted if n not in defined]
    check(f"every {kind} the host pipeline references is defined", not undefined and bool(wanted))
procs = host_pl.get("processors") or []
check("the profiling filter runs right after the scrape-metadata filter",
      procs[:2] == ["filter/cw_k8s_ci_v0_scrape_metadata", HOST_FILTER])
ours_procs = (((cfg.get("service") or {}).get("pipelines") or {}).get(PIPELINE) or {}).get("processors") or []
check("it differs from our pipeline only by that filter and its own scope transform",
      [p for p in procs if p not in ours_procs] == [HOST_FILTER, HOST_SCOPE] and
      [p for p in ours_procs if p not in procs] == ["transform/cw_k8s_ci_v0_set_scope_dcgm"])

# What the filter keeps, on the real output of AKS's exporter (captured from a managed node).
cond = (((cfg.get("processors") or {}).get(HOST_FILTER) or {}).get("metrics") or {}).get("metric") or [""]
m = re.fullmatch(r'not IsMatch\(name, "(.*)"\)', cond[0])
check("the filter condition has the expected shape: drop everything that is not DCGM_FI_PROF_*", m is not None)
AKS_SERVES = """
DCGM_FI_PROF_GR_ENGINE_ACTIVE DCGM_FI_PROF_DRAM_ACTIVE DCGM_FI_PROF_PIPE_TENSOR_ACTIVE
DCGM_FI_PROF_PCIE_TX_BYTES DCGM_FI_PROF_PCIE_RX_BYTES
DCGM_FI_DEV_GPU_UTIL DCGM_FI_DEV_FB_FREE DCGM_FI_DEV_FB_USED DCGM_FI_DEV_GPU_TEMP DCGM_FI_DEV_POWER_USAGE
DCGM_FI_DEV_SM_CLOCK DCGM_FI_DEV_MEM_CLOCK DCGM_FI_DEV_MEM_COPY_UTIL DCGM_FI_DEV_TOTAL_ENERGY_CONSUMPTION
DCGM_FI_DEV_DEC_UTIL DCGM_FI_DEV_ENC_UTIL DCGM_FI_DEV_FB_RESERVED DCGM_FI_DEV_MEMORY_TEMP
DCGM_FI_DEV_PCIE_REPLAY_COUNTER DCGM_FI_DEV_VGPU_LICENSE_STATUS
""".split()
if m:
    rx = re.compile(m.group(1))
    kept = [n for n in AKS_SERVES if rx.match(n)]
    check("of the families AKS's exporter serves, exactly its five profiling fields are kept",
          sorted(kept) == sorted(n for n in AKS_SERVES if n.startswith("DCGM_FI_PROF_")) and len(kept) == 5)
    check("the families our exporter also serves are dropped, so nothing is reported twice",
          not any(rx.match(n) for n in ("DCGM_FI_DEV_GPU_UTIL", "DCGM_FI_DEV_FB_USED", "DCGM_FI_DEV_GPU_TEMP")))
    check("a kept field is never one our own exporter requests on AKS",
          not set(kept) & set(aks_fields))

scope_stm = "\n".join(((cfg.get("processors") or {}).get(HOST_SCOPE) or {}).get("metric_statements", [{}])[0].get("statements") or [])
check("the scope names the dcgm-exporter project", 'set(scope.name, "github.com/NVIDIA/dcgm-exporter")' in scope_stm)
check("the scope blanks scope.version", 'set(scope.version, "")' in scope_stm)
check("this chart's exporter image tag is NOT stamped on series it did not produce",
      "4.7.0" not in scope_stm and "dcgm-exporter:" not in scope_stm)
units = "\n".join(((cfg.get("processors") or {}).get("transform/cw_k8s_ci_v0_set_unit") or {}).get("metric_statements", [{}])[0].get("statements") or [])
check("units exist for the two profiling names AKS uses and ours does not (ratios)",
      'set(unit, "1") where name == "DCGM_FI_PROF_GR_ENGINE_ACTIVE"' in units and
      'set(unit, "1") where name == "DCGM_FI_PROF_DRAM_ACTIVE"' in units)
check("the other three AKS profiling fields already have units",
      all(f'name == "{n}"' in units for n in ("DCGM_FI_PROF_PIPE_TENSOR_ACTIVE", "DCGM_FI_PROF_PCIE_TX_BYTES", "DCGM_FI_PROF_PCIE_RX_BYTES")))

# Off everywhere else: no receiver, job, filter, scope, pipeline, port or unit rule.
print(f"\n{YELLOW}[AKS profiling scrape is off everywhere else]{RESET}")
OFF_TOKENS = ("dcgm_host", "dcgm-host", "19400", "GR_ENGINE_ACTIVE", "DRAM_ACTIVE")
for label, name in (("AKS + profiling=enabled (ours serves them)", "AKS-prof-enabled"),
                    ("AKS + profiling=disabled (none asked for)", "AKS-prof-disabled"),
                    ("AKS + boolean true", "aks-prof-true"),
                    ("AKS + boolean false", "aks-prof-false"),
                    ("AKS + dcgmExporter disabled", "aks-off"),
                    ("EKS", "eks"), ("EKS + profiling=disabled", "EKS-prof-disabled"),
                    ("ROSA", "rosa"), ("K8S", "k8s"), ("GKE", "gke")):
    c, r = agent_otel(name)
    present = [t for t in OFF_TOKENS if t in r]
    check(f"{label}: no host scrape, filter, scope or unit rule", c and not present)

print(f"\n{YELLOW}=== Summary ==={RESET}")
if failed:
    print(f"{RED}{failed} of {passed + failed} checks failed.{RESET}")
    sys.exit(1)
print(f"{GREEN}All {passed} checks passed.{RESET}")
PY
