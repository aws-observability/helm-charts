#!/usr/bin/env bash
# Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
# SPDX-License-Identifier: Apache-2.0
#
# Pins the shape of the DCGM branch of the OTEL Container Insights pipeline on AKS.
#
# AKS exposes NVIDIA GPUs through two kinds of node pool, and DCGM runs in a
# different place on each:
#
#   --enable-managed-gpu  DCGM runs as a HOST service on :19400. The node is
#                         labelled kubernetes.azure.com/dcgm-exporter=enabled.
#   --gpu-driver install  DCGM runs as a POD on :9400, which this chart deploys.
#
# Two things have to hold at once, and neither is visible from the rendered text
# alone:
#
#   1. dcgmExporter.affinity allow-lists node.kubernetes.io/instance-type values
#      that are all EC2 instance types, so on AKS it matches no node and the
#      exporter daemonset never schedules -- on EITHER pool type. affinityAKS
#      replaces it in AKS mode, keying on the `accelerator` label instead.
#   2. The two paths must cover each GPU node exactly once. affinityAKS excludes
#      managed-GPU nodes with `kubernetes.azure.com/dcgm-exporter DoesNotExist`,
#      and the dcgm-host scrape job keeps only those same nodes. Drop either
#      half and a managed-GPU node is either reported twice -- once by the host
#      service and once by a pod that should not be there -- or not at all.
#
# A double-reported GPU looks like a working GPU, and a missing one looks like
# an idle node, so neither failure surfaces as an error. That is why this script
# asserts the two selectors are exact complements rather than asserting on
# output.
#
# Assertions run on the parsed otelConfig and on the DcgmExporter CR (PyYAML),
# not on rendered text, so they are independent of key order, line folding and
# string escaping.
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
    # $1 = k8sMode, $2 = dcgmExporter.enabled, $3 = output path
    "$HELM" template "$CHART_DIR" \
        --set region=us-west-2 \
        --set clusterName=test-cluster \
        --set otelContainerInsights.enabled=true \
        --set roleArn=arn:aws:iam::111122223333:role/test \
        --set "k8sMode=$1" \
        --set "dcgmExporter.enabled=$2" > "$3"
}

render AKS true  "${TMP_DIR}/aks.yaml"
render EKS true  "${TMP_DIR}/eks.yaml"
render AKS false "${TMP_DIR}/aks-off.yaml"

python3 - "${TMP_DIR}/aks.yaml" "${TMP_DIR}/eks.yaml" "${TMP_DIR}/aks-off.yaml" <<'PY'
import sys

import yaml

AGENT = "cloudwatch-agent"
PIPELINE = "metrics/cw_k8s_ci_v0_dcgm"
POD_RECEIVER = "prometheus/cw_k8s_ci_v0_dcgm"
HOST_RECEIVER = "prometheus/cw_k8s_ci_v0_dcgm_host"
HOST_JOB = "dcgm-host"
HOST_PORT = "19400"
POD_TARGET = "dcgm-exporter-service:9400"
MANAGED_LABEL = "kubernetes.azure.com/dcgm-exporter"
# Node SD returns every node in the cluster, so the job must narrow twice:
# to this agent's own node, and to managed-GPU pools.
OWN_NODE_SOURCE = "__meta_kubernetes_node_name"
MANAGED_SOURCE = "__meta_kubernetes_node_label_kubernetes_azure_com_dcgm_exporter"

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


def docs(path):
    with open(path) as f:
        return [d for d in yaml.safe_load_all(f) if d]


def otel_config(path):
    """otelConfig of the cloudwatch-agent CR, selected by name, parsed."""
    for doc in docs(path):
        if doc.get("kind") == "AmazonCloudWatchAgent" and \
                doc["metadata"]["name"] == AGENT:
            return yaml.safe_load(doc["spec"].get("otelConfig") or "{}") or {}
    return {}


def dcgm_cr(path):
    for doc in docs(path):
        if doc.get("kind") == "DcgmExporter":
            return doc
    return {}


def match_expressions(cr):
    terms = (((cr.get("spec") or {}).get("affinity") or {})
             .get("nodeAffinity") or {}) \
        .get("requiredDuringSchedulingIgnoredDuringExecution") or {}
    out = []
    for term in terms.get("nodeSelectorTerms") or []:
        out.extend(term.get("matchExpressions") or [])
    return out


def scrape_job(cfg, receiver):
    r = (cfg.get("receivers") or {}).get(receiver) or {}
    jobs = ((r.get("config") or {}).get("scrape_configs")) or []
    return jobs[0] if jobs else {}


def relabel(job, source):
    for rule in job.get("relabel_configs") or []:
        if source in (rule.get("source_labels") or []):
            return rule
    return {}


# --- k8sMode=AKS ----------------------------------------------------------------
print(f"\n{YELLOW}[k8sMode=AKS, dcgmExporter.enabled=true]{RESET}")
cfg = otel_config(sys.argv[1])
receivers = cfg.get("receivers") or {}
pipeline = ((cfg.get("service") or {}).get("pipelines") or {}).get(PIPELINE) or {}
chain = pipeline.get("receivers") or []
cr = dcgm_cr(sys.argv[1])
exprs = match_expressions(cr)
keys = {e.get("key"): e for e in exprs}

# Guards: without these, every assertion below could pass on empty input.
check(f"{AGENT} CR renders an otelConfig", bool(cfg))
check("DcgmExporter CR renders", bool(cr))
check(f"{PIPELINE} renders", bool(pipeline))

# 1. affinityAKS replaces the stock affinity. The stock one allow-lists EC2
#    instance types, which match no AKS node, so without the swap the exporter
#    daemonset never schedules on AKS at all.
check("DcgmExporter affinity keys off the `accelerator` label",
      "accelerator" in keys and keys["accelerator"].get("operator") == "In"
      and "nvidia" in (keys["accelerator"].get("values") or []))
check("DcgmExporter affinity does NOT allow-list instance types on AKS",
      "node.kubernetes.io/instance-type" not in keys)

# 2. The pod path excludes managed-GPU nodes, where DCGM already runs on the host.
check(f"DcgmExporter affinity excludes managed-GPU nodes ({MANAGED_LABEL} DoesNotExist)",
      MANAGED_LABEL in keys and keys[MANAGED_LABEL].get("operator") == "DoesNotExist")

# 3. The host path renders and narrows to this node, and to managed-GPU pools only.
host = scrape_job(cfg, HOST_RECEIVER)
check(f"{HOST_RECEIVER} renders", bool(host))
check(f"host job is named {HOST_JOB}", host.get("job_name") == HOST_JOB)
check("host job discovers nodes (role: node)",
      [sd.get("role") for sd in host.get("kubernetes_sd_configs") or []] == ["node"])
own = relabel(host, OWN_NODE_SOURCE)
check("host job keeps only this agent's own node",
      own.get("action") == "keep" and "K8S_NODE_NAME" in str(own.get("regex")))
managed = relabel(host, MANAGED_SOURCE)
check("host job keeps only managed-GPU nodes",
      managed.get("action") == "keep" and managed.get("regex") == "enabled")
check(f"host job targets :{HOST_PORT}",
      any(HOST_PORT in str(r.get("replacement")) for r in host.get("relabel_configs") or []))

# 4. The two selectors are exact complements: managed-GPU nodes are scraped by the
#    host job and excluded from the daemonset; every other GPU node is the reverse.
#    This is the property that keeps each GPU reported exactly once.
check("pod and host paths select on the same label, in opposite senses",
      keys.get(MANAGED_LABEL, {}).get("operator") == "DoesNotExist"
      and managed.get("regex") == "enabled")

# 5. The change is additive: the existing pod receiver still renders and both feed
#    the one DCGM pipeline, so a mixed cluster is covered by a single pipeline.
pod = scrape_job(cfg, POD_RECEIVER)
check(f"{POD_RECEIVER} still renders on AKS", bool(pod))
check(f"pod job still targets {POD_TARGET}",
      any(POD_TARGET in t for sc in pod.get("static_configs") or []
          for t in sc.get("targets") or []))
check(f"{PIPELINE} consumes both receivers",
      POD_RECEIVER in chain and HOST_RECEIVER in chain)

# 6. Every receiver the pipeline references is defined.
check(f"every receiver in {PIPELINE} is defined",
      all(r in receivers for r in chain))

# --- k8sMode=EKS (negative control) ---------------------------------------------
# Without this, the AKS additions could be rendering unconditionally and every
# assertion above would still pass.
print(f"\n{YELLOW}[k8sMode=EKS, dcgmExporter.enabled=true]{RESET}")
eks = otel_config(sys.argv[2])
eks_receivers = eks.get("receivers") or {}
eks_chain = (((eks.get("service") or {}).get("pipelines") or {})
             .get(PIPELINE) or {}).get("receivers") or []
eks_keys = {e.get("key") for e in match_expressions(dcgm_cr(sys.argv[2]))}
check(f"{AGENT} CR still renders an otelConfig", bool(eks))
check(f"no {HOST_RECEIVER} when k8sMode is not AKS", HOST_RECEIVER not in eks_receivers)
check(f"{PIPELINE} consumes only {POD_RECEIVER}", eks_chain == [POD_RECEIVER])
check("DcgmExporter keeps the stock instance-type affinity off AKS",
      "node.kubernetes.io/instance-type" in eks_keys)
check(f"DcgmExporter does not reference {MANAGED_LABEL} off AKS",
      MANAGED_LABEL not in eks_keys)

# --- dcgmExporter.enabled=false on AKS ------------------------------------------
# The AKS additions sit inside the dcgmExporter.enabled gate; this proves the gate
# still governs them.
print(f"\n{YELLOW}[k8sMode=AKS, dcgmExporter.enabled=false]{RESET}")
off = otel_config(sys.argv[3])
off_receivers = off.get("receivers") or {}
off_pipelines = (off.get("service") or {}).get("pipelines") or {}
check(f"{AGENT} CR still renders an otelConfig", bool(off))
check(f"no {POD_RECEIVER} when dcgmExporter is off", POD_RECEIVER not in off_receivers)
check(f"no {HOST_RECEIVER} when dcgmExporter is off", HOST_RECEIVER not in off_receivers)
check(f"no {PIPELINE} when dcgmExporter is off", PIPELINE not in off_pipelines)
check("no DcgmExporter CR when dcgmExporter is off", not dcgm_cr(sys.argv[3]))

total = passed + failed
print("\n=== Summary ===")
if failed:
    print(f"{RED}{failed} of {total} checks failed.{RESET}")
    sys.exit(1)
print(f"{GREEN}All {total} checks passed.{RESET}")
PY
