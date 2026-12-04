{{- define "otel-container-insights-cluster-scraper.config" -}}
extensions:
  sigv4auth/cw_k8s_ci_v0_cwotel:
    region: {{ .Values.region }}
    service: monitoring
  nodemetadatacache/cw_k8s_ci_v0:
    namespace: {{ .Release.Namespace }}

receivers:
  prometheus/cw_k8s_ci_v0_apiserver:
    config:
      scrape_configs:
        - job_name: kubernetes-apiserver
          scrape_interval: {{ .Values.otelContainerInsights.metricResolution }}
          scrape_timeout: {{ include "otel-container-insights.scrapeTimeout" . }}
          scheme: https
          tls_config:
            ca_file: /var/run/secrets/kubernetes.io/serviceaccount/ca.crt
            insecure_skip_verify: false
            {{- if or (eq .Values.k8sMode "AKS") (eq .Values.k8sMode "GKE") }}
            # Endpoints SD dials the apiserver by IP. On AKS and GKE the managed control-plane endpoint IP
            # is not in the serving cert's SANs (only DNS names + the ClusterIP are), so verify against a
            # DNS SAN instead. On EKS the endpoint IPs are in the SANs, so this is not needed there.
            server_name: kubernetes.default.svc
            {{- end }}
          bearer_token_file: /var/run/secrets/kubernetes.io/serviceaccount/token
          kubernetes_sd_configs:
            - role: endpoints
              namespaces:
                names:
                  - default
          relabel_configs:
            - source_labels: [__meta_kubernetes_service_name]
              action: keep
              regex: kubernetes
            - source_labels: [__meta_kubernetes_endpoint_port_name]
              action: keep
              regex: https
            - target_label: __metrics_path__
              replacement: /metrics

{{- if .Values.kubeStateMetrics.enabled }}
  prometheus/cw_k8s_ci_v0_kube_state_metrics:
    config:
      scrape_configs:
        - job_name: kube-state-metrics
          scrape_interval: {{ .Values.otelContainerInsights.metricResolution }}
          scrape_timeout: {{ include "otel-container-insights.scrapeTimeout" . }}
          scheme: https
          tls_config:
            ca_file: /etc/amazon-cloudwatch-observability-agent-cert/tls-ca.crt
          static_configs:
            - targets:
                - {{ include "kube-state-metrics.name" . }}.{{ .Release.Namespace }}.svc:{{ .Values.kubeStateMetrics.service.port }}
{{- end }}

{{- if and .Values.otelContainerInsights.solutions.enabled .Values.otelContainerInsights.solutions.knative.controlPlane.enabled }}
  prometheus/cw_k8s_ci_v0_knative_controlplane:
    config:
      scrape_configs:
        - job_name: knative-controlplane
          scrape_interval: {{ .Values.otelContainerInsights.metricResolution }}
          scrape_timeout: {{ include "otel-container-insights.scrapeTimeout" . }}
          # These serve plain HTTP on the "metrics" port with no auth, unlike the
          # KServe controller, so no scheme/tls/bearer here.
          kubernetes_sd_configs:
            - role: pod
              namespaces:
                names:
                  - {{ .Values.otelContainerInsights.solutions.knative.controlPlane.namespace }}
          relabel_configs:
            # Fully anchored by Prometheus, so the net-istio-* pods are excluded.
            - source_labels: [__meta_kubernetes_pod_label_app]
              action: keep
              regex: (autoscaler|activator|controller|webhook)
            - source_labels: [__meta_kubernetes_pod_container_port_name]
              action: keep
              regex: metrics
            - source_labels: [__meta_kubernetes_pod_name]
              target_label: pod
            - source_labels: [__meta_kubernetes_namespace]
              target_label: namespace
            - source_labels: [__meta_kubernetes_pod_node_name]
              target_label: node
{{- end }}

{{- if dig "enabled" false (.Values.otelPrometheusMonitor | default dict) }}
  # otelPrometheusMonitor: when otelContainerInsights is off, cloudwatch-agent.prometheus-monitor-config
  # keeps only the metrics/cw_k8s_ci_v0_prometheuscr pipeline and the components it lists, so
  # every component that pipeline uses must be defined in this template.
  # ServiceMonitor/PodMonitor scraping routed to the cluster-scraper via the
  # cloudwatch.aws.amazon.com/scraper: cluster-scraper annotation. This agent's Target Allocator serves the
  # routed scrape jobs (consistent-hashing across the cluster-scraper replicas); this receiver
  # pulls this collector's assigned shard. Requires the Target Allocator + prometheusCR to be
  # enabled for otelPrometheusMonitor.clusterScraperAgent and the POD_NAME env (set below).
  prometheus/cw_k8s_ci_v0_prometheuscr:
    target_allocator:
      endpoint: https://{{ .Values.otelPrometheusMonitor.clusterScraperAgent }}-target-allocator-service:80
      interval: {{ .Values.otelPrometheusMonitor.scrapeInterval }}
      collector_id: ${env:POD_NAME}
      tls:
        ca_file: /etc/amazon-cloudwatch-observability-agent-cert/tls-ca.crt
        cert_file: /etc/amazon-cloudwatch-observability-agent-ta-client-cert/client.crt
        key_file: /etc/amazon-cloudwatch-observability-agent-ta-client-cert/client.key
{{- end }}

{{- if and .Values.otelContainerInsights.solutions.enabled .Values.otelContainerInsights.solutions.karpenter.enabled }}
  prometheus/cw_k8s_ci_v0_karpenter:
    config:
      scrape_configs:
        - job_name: karpenter
          scrape_interval: {{ .Values.otelContainerInsights.metricResolution }}
          scrape_timeout: {{ include "otel-container-insights.scrapeTimeout" . }}
          metrics_path: /metrics
          kubernetes_sd_configs:
            - role: pod
              namespaces:
                names:
                  - {{ .Values.otelContainerInsights.solutions.karpenter.namespace }}
          relabel_configs:
            - source_labels: [__meta_kubernetes_pod_label_app_kubernetes_io_name]
              regex: karpenter
              action: keep
            - source_labels: [__meta_kubernetes_pod_container_port_name]
              regex: http-metrics
              action: keep
            - source_labels: [__meta_kubernetes_pod_name]
              target_label: pod
            - source_labels: [__meta_kubernetes_namespace]
              target_label: namespace
            - source_labels: [__meta_kubernetes_pod_node_name]
              target_label: node
{{- end }}

{{- if and .Values.otelContainerInsights.solutions.enabled .Values.otelContainerInsights.solutions.keda.enabled }}
  prometheus/cw_k8s_ci_v0_keda:
    config:
      scrape_configs:
        - job_name: keda
          scrape_interval: {{ .Values.otelContainerInsights.metricResolution }}
          scrape_timeout: {{ include "otel-container-insights.scrapeTimeout" . }}
          metrics_path: /metrics
          kubernetes_sd_configs:
            - role: pod
              namespaces:
                names:
                  - {{ .Values.otelContainerInsights.solutions.keda.namespace }}
          relabel_configs:
            - source_labels: [__meta_kubernetes_pod_label_app_kubernetes_io_name]
              regex: keda-operator
              action: keep
            - source_labels: [__meta_kubernetes_pod_container_port_name]
              regex: metrics
              action: keep
            - source_labels: [__meta_kubernetes_pod_name]
              target_label: pod
            - source_labels: [__meta_kubernetes_namespace]
              target_label: namespace
            - source_labels: [__meta_kubernetes_pod_node_name]
              target_label: node
{{- end }}

{{- if and .Values.otelContainerInsights.solutions.enabled .Values.otelContainerInsights.solutions.kserve.controlPlane.enabled }}
  prometheus/cw_k8s_ci_v0_kserve_controlplane:
    config:
      scrape_configs:
        - job_name: kserve-controlplane
          scrape_interval: {{ .Values.otelContainerInsights.metricResolution }}
          scrape_timeout: {{ include "otel-container-insights.scrapeTimeout" . }}
          scheme: https
          # The plain metrics bind to 127.0.0.1:8080, so they are only reachable via
          # the kube-rbac-proxy on :8443, which serves a self-signed cert.
          tls_config:
            insecure_skip_verify: true
          bearer_token_file: /var/run/secrets/kubernetes.io/serviceaccount/token
          metrics_path: /metrics
          # Found by label like Karpenter and KEDA, so a cluster without KServe
          # discovers nothing rather than failing a fixed Service address.
          kubernetes_sd_configs:
            - role: pod
              namespaces:
                names:
                  - {{ .Values.otelContainerInsights.solutions.kserve.controlPlane.namespace }}
              selectors:
                - role: pod
                  label: control-plane=kserve-controller-manager
          relabel_configs:
            - source_labels: [__meta_kubernetes_pod_container_port_number]
              regex: "8443"
              action: keep
            - source_labels: [__meta_kubernetes_pod_phase]
              regex: Running
              action: keep
            - source_labels: [__meta_kubernetes_pod_name]
              target_label: pod
            - source_labels: [__meta_kubernetes_namespace]
              target_label: namespace
            - source_labels: [__meta_kubernetes_pod_node_name]
              target_label: node
{{- end }}

processors:
  filter/cw_k8s_ci_v0_scrape_metadata:
    error_mode: ignore
    metrics:
      metric:
        - IsMatch(name, "^(up|scrape_duration_seconds|scrape_samples_scraped|scrape_samples_post_metric_relabeling|scrape_series_added)$")

{{- if dig "enabled" false (.Values.otelPrometheusMonitor | default dict) }}
  # ServiceMonitor/PodMonitor pipeline: drop the scrape metadata series but keep up, so
  # up == 0 shows a monitor target that fails to scrape (auth rejected, pod down, wrong port).
  filter/cw_k8s_ci_v0_prometheuscr_scrape_metadata:
    error_mode: ignore
    metrics:
      metric:
        - IsMatch(name, "^(scrape_duration_seconds|scrape_samples_scraped|scrape_samples_post_metric_relabeling|scrape_series_added)$")
{{- end }}

  # Drop receiver-injected deprecated semconv attributes; their current-spelling
  # twins (server.address, server.port, url.scheme) carry the same values and stay.
  transform/cw_k8s_ci_v0_drop_deprecated_semconv:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          - delete_key(attributes, "net.host.name") where attributes["net.host.name"] != nil
          - delete_key(attributes, "net.host.port") where attributes["net.host.port"] != nil
          - delete_key(attributes, "http.scheme") where attributes["http.scheme"] != nil

  transform/cw_k8s_ci_v0_set_unit:
    error_mode: ignore
    metric_statements:
      - context: metric
        statements:
          # ── Suffix-based ──
          # Time
          - set(unit, "s") where IsMatch(name, ".*_seconds(_total)?$")
          - set(unit, "ms") where IsMatch(name, ".*_milliseconds(_total)?$")
          - set(unit, "us") where IsMatch(name, ".*_microseconds(_total)?$")
          - set(unit, "ns") where IsMatch(name, ".*_nanoseconds(_total)?$")
          # Bytes
          - set(unit, "By") where IsMatch(name, ".*_bytes(_total)?$")
          - set(unit, "KBy") where IsMatch(name, ".*_kilobytes(_total)?$")
          - set(unit, "MBy") where IsMatch(name, ".*_megabytes(_total)?$")
          - set(unit, "GBy") where IsMatch(name, ".*_gigabytes(_total)?$")
          - set(unit, "KiBy") where IsMatch(name, ".*_kibibytes(_total)?$")
          - set(unit, "MiBy") where IsMatch(name, ".*_mebibytes(_total)?$")
          - set(unit, "GiBy") where IsMatch(name, ".*_gibibytes(_total)?$")
          # Other
          - set(unit, "Cel") where IsMatch(name, ".*_celsius$")
          - set(unit, "Hz") where IsMatch(name, ".*_hertz$")
          - set(unit, "1") where IsMatch(name, ".*_ratio$")
          - set(unit, "%") where IsMatch(name, ".*_percent$")
          - set(unit, "V") where IsMatch(name, ".*_volts$")
          - set(unit, "W") where IsMatch(name, ".*_watts$")
          - set(unit, "J") where IsMatch(name, ".*_joules$")
          - set(unit, "A") where IsMatch(name, ".*_amperes$")
          - set(unit, "m") where IsMatch(name, ".*_meters(_total)?$")
          # ── Counters with only _total suffix (dimensionless count) ──
          - set(unit, "1") where unit == "" and IsMatch(name, ".*_total$")

  metricstarttime/cw_k8s_ci_v0:

  transform/cw_k8s_ci_v0_apiserver_extract_version:
    error_mode: ignore
    metric_statements:
      - context: datapoint
        statements:
          - set(resource.attributes["k8s.apiserver.version"], attributes["git_version"]) where attributes["git_version"] != nil and attributes["git_version"] != ""

  filter/cw_k8s_ci_v0_apiserver_build_info:
    error_mode: ignore
    metrics:
      metric:
        - name == "kubernetes_build_info"

  transform/cw_k8s_ci_v0_set_scope_apiserver:
    error_mode: ignore
    metric_statements:
      - context: scope
        statements:
          - set(scope.version, resource.attributes["k8s.apiserver.version"]) where resource.attributes["k8s.apiserver.version"] != nil
          - set(scope.schema_url, "")
          - set(attributes["cloudwatch.source"], "cloudwatch-agent")
          - set(attributes["cloudwatch.solution"], "k8s-otel-container-insights")
          - set(attributes["cloudwatch.pipeline"], "apiserver")

  transform/cw_k8s_ci_v0_apiserver_cleanup_version:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          - delete_key(attributes, "k8s.apiserver.version") where attributes["k8s.apiserver.version"] != nil

{{- if .Values.kubeStateMetrics.enabled }}
  transform/cw_k8s_ci_v0_set_scope_kube_state_metrics:
    error_mode: ignore
    metric_statements:
      - context: scope
        statements:
          - set(scope.name, "github.com/kubernetes/kube-state-metrics")
          - set(scope.version, "{{ include "kube-state-metrics.scopeVersion" . }}")
          - set(scope.schema_url, "")
          - set(attributes["cloudwatch.source"], "cloudwatch-agent")
          - set(attributes["cloudwatch.solution"], "k8s-otel-container-insights")
          - set(attributes["cloudwatch.pipeline"], "kube-state-metrics")
{{- end }}

{{- if and .Values.otelContainerInsights.solutions.enabled .Values.otelContainerInsights.solutions.knative.controlPlane.enabled }}
  # Drop runtime noise, keep the scaling decision, activator and reconcile
  # families. Serving <= 1.18 emitted the runtime metrics per component
  # (autoscaler_go_*), >= 1.19 emits them bare, so both patterns are needed --
  # ".*_go_.*" does not match "go_*".
  filter/cw_k8s_ci_v0_knative_controlplane_keep:
    error_mode: ignore
    metrics:
      metric:
        - 'IsMatch(name, ".*_go_.*")'
        - 'IsMatch(name, "^go_.*")'
        - 'IsMatch(name, "^process_.*")'
        - 'IsMatch(name, "^promhttp_.*")'

  transform/cw_k8s_ci_v0_set_scope_knative_controlplane:
    error_mode: ignore
    metric_statements:
      - context: scope
        statements:
          - set(scope.name, "knative.dev/serving")
          - set(scope.schema_url, "")
          - set(attributes["cloudwatch.source"], "cloudwatch-agent")
          - set(attributes["cloudwatch.solution"], "k8s-otel-container-insights")
          - set(attributes["cloudwatch.pipeline"], "knative-controlplane")

  groupbyattrs/cw_k8s_ci_v0_knative_controlplane:
    keys:
      - pod
      - namespace
      - node

  transform/cw_k8s_ci_v0_knative_controlplane_promote:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          - set(attributes["k8s.pod.name"], attributes["pod"]) where attributes["pod"] != nil
          - set(attributes["k8s.namespace.name"], attributes["namespace"]) where attributes["namespace"] != nil
          - set(attributes["k8s.node.name"], attributes["node"]) where attributes["node"] != nil
      - context: datapoint
        statements:
          - set(attributes["pod"], resource.attributes["pod"]) where resource.attributes["pod"] != nil
          - set(attributes["namespace"], resource.attributes["namespace"]) where resource.attributes["namespace"] != nil
          - set(attributes["node"], resource.attributes["node"]) where resource.attributes["node"] != nil
      # Drop the resource-level raw copies; the datapoint block above already copied
      # them down. Must run after it — statement groups execute in declaration order.
      - context: resource
        statements:
          - delete_key(attributes, "pod") where attributes["pod"] != nil
          - delete_key(attributes, "namespace") where attributes["namespace"] != nil
          - delete_key(attributes, "node") where attributes["node"] != nil

  # Cloud-level attributes only, as for Karpenter and KEDA: this pipeline runs
  # on the cluster-scraper, so host and AZ would describe its node, not the target's.
  resourcedetection/cw_k8s_ci_v0_knative_controlplane:
    {{- if eq .Values.k8sMode "AKS" }}
    detectors: [aks, azure]
    aks:
      resource_attributes:
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        k8s.cluster.name: { enabled: false }
    azure:
      resource_attributes:
        azure.resourcegroup.name: { enabled: true }
        azure.vm.name: { enabled: false }
        azure.vm.scaleset.name: { enabled: false }
        azure.vm.size: { enabled: false }
        cloud.account.id: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        cloud.region: { enabled: true }
        host.id: { enabled: false }
        host.name: { enabled: false }
    {{- else if eq .Values.k8sMode "GKE" }}
    detectors: [gcp]
    gcp:
      resource_attributes:
        cloud.account.id: { enabled: true }
        cloud.availability_zone: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        cloud.region: { enabled: true }
        host.id: { enabled: false }
        host.name: { enabled: false }
        k8s.cluster.name: { enabled: false }
    {{- else }}
    detectors: [eks, ec2]
    ec2:
      resource_attributes:
        host.id: { enabled: false }
        host.type: { enabled: false }
        host.name: { enabled: false }
        host.image.id: { enabled: false }
        cloud.provider: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.region: { enabled: true }
        cloud.availability_zone: { enabled: false }
        cloud.account.id: { enabled: true }
    {{- end }}
{{- end }}

{{- if dig "enabled" false (.Values.otelPrometheusMonitor | default dict) }}
  transform/cw_k8s_ci_v0_set_scope_prometheuscr:
    error_mode: ignore
    metric_statements:
      - context: scope
        statements:
          - set(scope.schema_url, "")
          - set(attributes["cloudwatch.source"], "cloudwatch-agent")
          - set(attributes["cloudwatch.solution"], "k8s-otel-prometheus-monitors")
          - set(attributes["cloudwatch.pipeline"], "prometheus-monitors")
{{- end }}

{{- if and .Values.otelContainerInsights.solutions.enabled .Values.otelContainerInsights.solutions.karpenter.enabled }}
  transform/cw_k8s_ci_v0_set_scope_karpenter:
    error_mode: ignore
    metric_statements:
      - context: scope
        statements:
          - set(scope.name, "github.com/aws/karpenter")
          - set(scope.schema_url, "")
          - set(attributes["cloudwatch.source"], "cloudwatch-agent")
          - set(attributes["cloudwatch.solution"], "k8s-otel-container-insights")
          - set(attributes["cloudwatch.pipeline"], "karpenter")

  # Promote scraped pod/namespace/node labels to OTel K8s resource attributes.
  # This allows the shared k8sattributes processor to enrich with deployment/workload info.
  groupbyattrs/cw_k8s_ci_v0_karpenter:
    keys:
      - pod
      - namespace
      - node

  transform/cw_k8s_ci_v0_karpenter_promote:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          - set(attributes["k8s.pod.name"], attributes["pod"]) where attributes["pod"] != nil
          - set(attributes["k8s.namespace.name"], attributes["namespace"]) where attributes["namespace"] != nil
          - set(attributes["k8s.node.name"], attributes["node"]) where attributes["node"] != nil
      - context: datapoint
        statements:
          - set(attributes["pod"], resource.attributes["pod"]) where resource.attributes["pod"] != nil
          - set(attributes["namespace"], resource.attributes["namespace"]) where resource.attributes["namespace"] != nil
          - set(attributes["node"], resource.attributes["node"]) where resource.attributes["node"] != nil
      # Drop the resource-level raw copies; the datapoint block above already copied
      # them down. Must run after it — statement groups execute in declaration order.
      - context: resource
        statements:
          - delete_key(attributes, "pod") where attributes["pod"] != nil
          - delete_key(attributes, "namespace") where attributes["namespace"] != nil
          - delete_key(attributes, "node") where attributes["node"] != nil

  # Karpenter-specific resource detection: only cloud-level attributes (region, account).
  # No host/AZ attributes — those would incorrectly reflect the scraper's node, not Karpenter's.
  resourcedetection/cw_k8s_ci_v0_karpenter:
    {{- if eq .Values.k8sMode "AKS" }}
    detectors: [aks, azure]
    aks:
      resource_attributes:
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        k8s.cluster.name: { enabled: false }
    azure:
      resource_attributes:
        azure.resourcegroup.name: { enabled: true }
        azure.vm.name: { enabled: false }
        azure.vm.scaleset.name: { enabled: false }
        azure.vm.size: { enabled: false }
        cloud.account.id: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        cloud.region: { enabled: true }
        host.id: { enabled: false }
        host.name: { enabled: false }
    {{- else if eq .Values.k8sMode "GKE" }}
    detectors: [gcp]
    gcp:
      resource_attributes:
        cloud.account.id: { enabled: true }
        cloud.availability_zone: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        cloud.region: { enabled: true }
        host.id: { enabled: false }
        host.name: { enabled: false }
        k8s.cluster.name: { enabled: false }
    {{- else }}
    detectors: [eks, ec2]
    ec2:
      resource_attributes:
        host.id: { enabled: false }
        host.type: { enabled: false }
        host.name: { enabled: false }
        host.image.id: { enabled: false }
        cloud.provider: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.region: { enabled: true }
        cloud.availability_zone: { enabled: false }
        cloud.account.id: { enabled: true }
    {{- end }}
{{- end }}

{{- if and .Values.otelContainerInsights.solutions.enabled .Values.otelContainerInsights.solutions.keda.enabled }}
  # Drop generic client-go / control-plane metrics that KEDA's Go runtime exposes.
  # These conflict with the apiserver pipeline which owns them with a different scope.
  filter/cw_k8s_ci_v0_keda_drop_non_keda:
    error_mode: ignore
    metrics:
      metric:
        - IsMatch(name, "^(rest_client_.*|apiserver_.*|workqueue_.*|process_.*|go_.*)$")

  transform/cw_k8s_ci_v0_set_scope_keda:
    error_mode: ignore
    metric_statements:
      - context: scope
        statements:
          - set(scope.name, "github.com/kedacore/keda")
          - set(scope.schema_url, "")
          - set(attributes["cloudwatch.source"], "cloudwatch-agent")
          - set(attributes["cloudwatch.solution"], "k8s-otel-container-insights")
          - set(attributes["cloudwatch.pipeline"], "keda")

  groupbyattrs/cw_k8s_ci_v0_keda:
    keys:
      - pod
      - namespace
      - node

  transform/cw_k8s_ci_v0_keda_promote:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          - set(attributes["k8s.pod.name"], attributes["pod"]) where attributes["pod"] != nil
          - set(attributes["k8s.namespace.name"], attributes["namespace"]) where attributes["namespace"] != nil
          - set(attributes["k8s.node.name"], attributes["node"]) where attributes["node"] != nil
      - context: datapoint
        statements:
          - set(attributes["pod"], resource.attributes["pod"]) where resource.attributes["pod"] != nil
          - set(attributes["namespace"], resource.attributes["namespace"]) where resource.attributes["namespace"] != nil
          - set(attributes["node"], resource.attributes["node"]) where resource.attributes["node"] != nil
      # Drop the resource-level raw copies; the datapoint block above already copied
      # them down. Must run after it — statement groups execute in declaration order.
      - context: resource
        statements:
          - delete_key(attributes, "pod") where attributes["pod"] != nil
          - delete_key(attributes, "namespace") where attributes["namespace"] != nil
          - delete_key(attributes, "node") where attributes["node"] != nil

  resourcedetection/cw_k8s_ci_v0_keda:
    {{- if eq .Values.k8sMode "AKS" }}
    detectors: [aks, azure]
    aks:
      resource_attributes:
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        k8s.cluster.name: { enabled: false }
    azure:
      resource_attributes:
        azure.resourcegroup.name: { enabled: true }
        azure.vm.name: { enabled: false }
        azure.vm.scaleset.name: { enabled: false }
        azure.vm.size: { enabled: false }
        cloud.account.id: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        cloud.region: { enabled: true }
        host.id: { enabled: false }
        host.name: { enabled: false }
    {{- else if eq .Values.k8sMode "GKE" }}
    detectors: [gcp]
    gcp:
      resource_attributes:
        cloud.account.id: { enabled: true }
        cloud.availability_zone: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        cloud.region: { enabled: true }
        host.id: { enabled: false }
        host.name: { enabled: false }
        k8s.cluster.name: { enabled: false }
    {{- else }}
    detectors: [eks, ec2]
    ec2:
      resource_attributes:
        host.id: { enabled: false }
        host.type: { enabled: false }
        host.name: { enabled: false }
        host.image.id: { enabled: false }
        cloud.provider: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.region: { enabled: true }
        cloud.availability_zone: { enabled: false }
        cloud.account.id: { enabled: true }
    {{- end }}
{{- end }}

{{- if and .Values.otelContainerInsights.solutions.enabled .Values.otelContainerInsights.solutions.kserve.controlPlane.enabled }}
  # Keep the operator's reconcile and leader-election families. workqueue_* and
  # rest_client_* are client-go's, which the apiserver pipeline already owns under
  # its own scope; dropped for the same reason as in filter/cw_k8s_ci_v0_keda_drop_non_keda.
  filter/cw_k8s_ci_v0_kserve_controlplane_keep:
    error_mode: ignore
    metrics:
      metric:
        - 'not IsMatch(name, "^(controller_runtime_|leader_election_).*")'

  transform/cw_k8s_ci_v0_set_scope_kserve_controlplane:
    error_mode: ignore
    metric_statements:
      - context: scope
        statements:
          - set(scope.name, "github.com/kserve/kserve")
          - set(scope.schema_url, "")
          - set(attributes["cloudwatch.source"], "cloudwatch-agent")
          - set(attributes["cloudwatch.solution"], "k8s-otel-container-insights")
          - set(attributes["cloudwatch.pipeline"], "kserve-controlplane")

  groupbyattrs/cw_k8s_ci_v0_kserve_controlplane:
    keys:
      - pod
      - namespace
      - node

  transform/cw_k8s_ci_v0_kserve_controlplane_promote:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          - set(attributes["k8s.pod.name"], attributes["pod"]) where attributes["pod"] != nil
          - set(attributes["k8s.namespace.name"], attributes["namespace"]) where attributes["namespace"] != nil
          - set(attributes["k8s.node.name"], attributes["node"]) where attributes["node"] != nil
      - context: datapoint
        statements:
          - set(attributes["pod"], resource.attributes["pod"]) where resource.attributes["pod"] != nil
          - set(attributes["namespace"], resource.attributes["namespace"]) where resource.attributes["namespace"] != nil
          - set(attributes["node"], resource.attributes["node"]) where resource.attributes["node"] != nil
      # Drop the resource-level raw copies; the datapoint block above already copied
      # them down. Must run after it — statement groups execute in declaration order.
      - context: resource
        statements:
          - delete_key(attributes, "pod") where attributes["pod"] != nil
          - delete_key(attributes, "namespace") where attributes["namespace"] != nil
          - delete_key(attributes, "node") where attributes["node"] != nil

  # Cloud-level attributes only, as for Karpenter and KEDA: this pipeline runs
  # on the cluster-scraper, so host and AZ would describe its node, not the target's.
  resourcedetection/cw_k8s_ci_v0_kserve_controlplane:
    {{- if eq .Values.k8sMode "AKS" }}
    detectors: [aks, azure]
    aks:
      resource_attributes:
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        k8s.cluster.name: { enabled: false }
    azure:
      resource_attributes:
        azure.resourcegroup.name: { enabled: true }
        azure.vm.name: { enabled: false }
        azure.vm.scaleset.name: { enabled: false }
        azure.vm.size: { enabled: false }
        cloud.account.id: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        cloud.region: { enabled: true }
        host.id: { enabled: false }
        host.name: { enabled: false }
    {{- else if eq .Values.k8sMode "GKE" }}
    detectors: [gcp]
    gcp:
      resource_attributes:
        cloud.account.id: { enabled: true }
        cloud.availability_zone: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        cloud.region: { enabled: true }
        host.id: { enabled: false }
        host.name: { enabled: false }
        k8s.cluster.name: { enabled: false }
    {{- else }}
    detectors: [eks, ec2]
    ec2:
      resource_attributes:
        host.id: { enabled: false }
        host.type: { enabled: false }
        host.name: { enabled: false }
        host.image.id: { enabled: false }
        cloud.provider: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.region: { enabled: true }
        cloud.availability_zone: { enabled: false }
        cloud.account.id: { enabled: true }
    {{- end }}
{{- end }}

  transform/cw_k8s_ci_v0_set_cluster_name:
    error_mode: ignore
    metric_statements:
      - context: datapoint
        statements:
          - set(resource.attributes["k8s.cluster.name"], "{{ .Values.clusterName }}")

{{- if .Values.kubeStateMetrics.enabled }}
  transform/cw_k8s_ci_v0_ksm_clean_resource:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          # Remove scraper pod's own K8s identity so only KSM-promoted values remain.
          - delete_key(attributes, "k8s.pod.name")
          - delete_key(attributes, "k8s.pod.uid")
          - delete_key(attributes, "k8s.namespace.name")
          - delete_key(attributes, "k8s.node.name")
          - delete_key(attributes, "k8s.container.name")
          - delete_key(attributes, "k8s.deployment.name")
          - delete_key(attributes, "k8s.replicaset.name")
          - delete_key(attributes, "k8s.workload.name")
          - delete_key(attributes, "k8s.workload.type")

  # Split the single Prometheus scrape resource into per-pod resources.
  # groupbyattrs moves datapoint labels to resource scope, creating one resource
  # per unique (pod, namespace, uid, node) combination.
  groupbyattrs/cw_k8s_ci_v0_ksm:
    keys:
      - pod
      - namespace
      - uid
      - node
      - container
      - owner_name
      - owner_kind
      - deployment
      - daemonset
      - statefulset
      - replicaset
      - job_name
      - cronjob

  # Rename raw Prometheus label names (now in resource scope from groupbyattrs)
  # to OTel semantic convention names. The raw names are copied back to datapoint
  # scope for dashboard compatibility, then the resource-scope copies are deleted.
  transform/cw_k8s_ci_v0_ksm_promote:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          - set(attributes["k8s.pod.name"], attributes["pod"]) where attributes["pod"] != nil
          - set(attributes["k8s.namespace.name"], attributes["namespace"]) where attributes["namespace"] != nil
          - set(attributes["k8s.node.name"], attributes["node"]) where attributes["node"] != nil
          - set(attributes["k8s.pod.uid"], attributes["uid"]) where attributes["uid"] != nil
          - set(attributes["k8s.container.name"], attributes["container"]) where attributes["container"] != nil
          # Workload identity from owner references (kube_pod_owner metric)
          - set(attributes["k8s.workload.name"], attributes["owner_name"]) where attributes["owner_name"] != nil
          - set(attributes["k8s.workload.type"], attributes["owner_kind"]) where attributes["owner_kind"] != nil
          # K8s object names from object-level metrics (deployment, daemonset, etc.)
          - set(attributes["k8s.deployment.name"], attributes["deployment"]) where attributes["deployment"] != nil
          - set(attributes["k8s.daemonset.name"], attributes["daemonset"]) where attributes["daemonset"] != nil
          - set(attributes["k8s.statefulset.name"], attributes["statefulset"]) where attributes["statefulset"] != nil
          - set(attributes["k8s.job.name"], attributes["job_name"]) where attributes["job_name"] != nil
          - set(attributes["k8s.cronjob.name"], attributes["cronjob"]) where attributes["cronjob"] != nil
          - set(attributes["k8s.replicaset.name"], attributes["replicaset"]) where attributes["replicaset"] != nil
      - context: datapoint
        statements:
          # Restore raw Prometheus names to datapoint scope (groupbyattrs removed them).
          - set(attributes["pod"], resource.attributes["pod"]) where resource.attributes["pod"] != nil
          - set(attributes["namespace"], resource.attributes["namespace"]) where resource.attributes["namespace"] != nil
          - set(attributes["node"], resource.attributes["node"]) where resource.attributes["node"] != nil
          - set(attributes["uid"], resource.attributes["uid"]) where resource.attributes["uid"] != nil
          - set(attributes["container"], resource.attributes["container"]) where resource.attributes["container"] != nil
          - set(attributes["deployment"], resource.attributes["deployment"]) where resource.attributes["deployment"] != nil
          - set(attributes["daemonset"], resource.attributes["daemonset"]) where resource.attributes["daemonset"] != nil
          - set(attributes["statefulset"], resource.attributes["statefulset"]) where resource.attributes["statefulset"] != nil
          - set(attributes["replicaset"], resource.attributes["replicaset"]) where resource.attributes["replicaset"] != nil
          - set(attributes["job_name"], resource.attributes["job_name"]) where resource.attributes["job_name"] != nil
          - set(attributes["cronjob"], resource.attributes["cronjob"]) where resource.attributes["cronjob"] != nil
          - set(attributes["owner_name"], resource.attributes["owner_name"]) where resource.attributes["owner_name"] != nil
          - set(attributes["owner_kind"], resource.attributes["owner_kind"]) where resource.attributes["owner_kind"] != nil
      # Drop the resource-level raw copies; the datapoint block above already copied
      # them down. Must run after it — statement groups execute in declaration order.
      - context: resource
        statements:
          - delete_key(attributes, "pod") where attributes["pod"] != nil
          - delete_key(attributes, "namespace") where attributes["namespace"] != nil
          - delete_key(attributes, "node") where attributes["node"] != nil
          - delete_key(attributes, "uid") where attributes["uid"] != nil
          - delete_key(attributes, "container") where attributes["container"] != nil
          - delete_key(attributes, "owner_name") where attributes["owner_name"] != nil
          - delete_key(attributes, "owner_kind") where attributes["owner_kind"] != nil
          - delete_key(attributes, "deployment") where attributes["deployment"] != nil
          - delete_key(attributes, "daemonset") where attributes["daemonset"] != nil
          - delete_key(attributes, "statefulset") where attributes["statefulset"] != nil
          - delete_key(attributes, "replicaset") where attributes["replicaset"] != nil
          - delete_key(attributes, "job_name") where attributes["job_name"] != nil
          - delete_key(attributes, "cronjob") where attributes["cronjob"] != nil

  k8sattributes/cw_k8s_ci_v0_node:
    auth_type: serviceAccount
    passthrough: false
    extract:
      metadata:
        - k8s.node.name
      labels:
        {{- include "otel-container-insights.k8sattributesLabels" (dict "Values" .Values "from" "node") | trim | nindent 8 }}
    pod_association:
      - sources:
          - from: resource_attribute
            name: k8s.node.name

  {{- if include "otel-container-insights.metricsNamespaceFilterEnabled" . }}

  {{- include "otel-container-insights.namespaceFilter" (dict "Values" .Values "signal" "metrics") | nindent 2 }}
  {{- end }}

  # Only nodemetadataenricher sets host.id here, so an AZ without it is the scraper's: take the node's zone label
  # instead. This runs after set_cloud_resource_id, so GKE's resource ID still gets the detected zone.
  transform/cw_k8s_ci_v0_ksm_zone:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          - delete_key(attributes, "cloud.availability_zone") where attributes["host.id"] == nil
          # Skip digit-only values: on AKS nodes outside availability zones, the zone label holds the fault domain (0, 1, ...), not a zone.
          - set(attributes["cloud.availability_zone"], attributes["k8s.node.label.topology.kubernetes.io/zone"]) where attributes["host.id"] == nil and attributes["k8s.node.label.topology.kubernetes.io/zone"] != nil and not IsMatch(attributes["k8s.node.label.topology.kubernetes.io/zone"], "^[0-9]+$")
{{- end }}

  k8sattributes/cw_k8s_ci_v0_pod:
    auth_type: serviceAccount
    passthrough: false
    extract:
      metadata:
        - k8s.pod.uid
        - k8s.node.name
        - k8s.deployment.name
        - k8s.statefulset.name
        - k8s.daemonset.name
        - k8s.replicaset.name
        - k8s.job.name
        - k8s.cronjob.name
      # The annotations and labels that transform/cw_k8s_ci_v0_service_identity
      # reads (_service-identity.tpl).
      annotations:
        {{- include "service-identity.extractAnnotations" . | nindent 8 }}
      labels:
        # $$$1 is Helm escaping: $$$ → $$ (Helm) → $ (OTel env resolver) → literal $1 backreference
        {{- include "otel-container-insights.k8sattributesLabels" (dict "Values" .Values "from" "pod") | trim | nindent 8 }}
        {{- with include "service-identity.extractLabels" . | trim }}
        {{- . | nindent 8 }}
        {{- end }}
    pod_association:
      - sources:
          - from: resource_attribute
            name: k8s.pod.name
          - from: resource_attribute
            name: k8s.namespace.name

  transform/cw_k8s_ci_v0_set_workload:
    error_mode: ignore
    metric_statements:
      - context: datapoint
        statements:
          - set(resource.attributes["k8s.workload.name"], resource.attributes["k8s.deployment.name"]) where resource.attributes["k8s.workload.name"] == nil and resource.attributes["k8s.deployment.name"] != nil
          - set(resource.attributes["k8s.workload.type"], "Deployment") where resource.attributes["k8s.workload.type"] == nil and resource.attributes["k8s.deployment.name"] != nil
          - set(resource.attributes["k8s.workload.name"], resource.attributes["k8s.statefulset.name"]) where resource.attributes["k8s.workload.name"] == nil and resource.attributes["k8s.statefulset.name"] != nil
          - set(resource.attributes["k8s.workload.type"], "StatefulSet") where resource.attributes["k8s.workload.type"] == nil and resource.attributes["k8s.statefulset.name"] != nil
          - set(resource.attributes["k8s.workload.name"], resource.attributes["k8s.daemonset.name"]) where resource.attributes["k8s.workload.name"] == nil and resource.attributes["k8s.daemonset.name"] != nil
          - set(resource.attributes["k8s.workload.type"], "DaemonSet") where resource.attributes["k8s.workload.type"] == nil and resource.attributes["k8s.daemonset.name"] != nil
          - set(resource.attributes["k8s.workload.name"], resource.attributes["k8s.job.name"]) where resource.attributes["k8s.workload.name"] == nil and resource.attributes["k8s.job.name"] != nil
          - set(resource.attributes["k8s.workload.type"], "Job") where resource.attributes["k8s.workload.type"] == nil and resource.attributes["k8s.job.name"] != nil
          - set(resource.attributes["k8s.workload.name"], resource.attributes["k8s.cronjob.name"]) where resource.attributes["k8s.workload.name"] == nil and resource.attributes["k8s.cronjob.name"] != nil
          - set(resource.attributes["k8s.workload.type"], "CronJob") where resource.attributes["k8s.workload.type"] == nil and resource.attributes["k8s.cronjob.name"] != nil
          - set(resource.attributes["k8s.workload.name"], resource.attributes["k8s.replicaset.name"]) where resource.attributes["k8s.workload.name"] == nil and resource.attributes["k8s.replicaset.name"] != nil
          - set(resource.attributes["k8s.workload.type"], "ReplicaSet") where resource.attributes["k8s.workload.type"] == nil and resource.attributes["k8s.replicaset.name"] != nil

  {{- if or .Values.kubeStateMetrics.enabled (dig "enabled" false (.Values.otelPrometheusMonitor | default dict)) }}

  # Service identity for kube-state-metrics and ServiceMonitor/PodMonitor series,
  # with the same parameters as the node agent's metrics processor of the same
  # name, so a pod's state metrics, its resource metrics and its monitor series
  # carry the same service.name and service.instance.id. The receiver's job name
  # is kept only on series about no workload, such as node and namespace series.
  {{- include "service-identity.processor" (dict "Values" .Values "name" "transform/cw_k8s_ci_v0_service_identity" "groups" (list "metric_statements") "inputs" (list "kserveInferenceService") "receiverDefault" true) | nindent 2 }}
  {{- end }}

  # The other pipelines that use k8sattributes/cw_k8s_ci_v0_pod scrape the
  # chart's own control-plane targets and keep the receiver's service identity;
  # they only drop the inputs that k8sattributes extracted for the chain.
  {{- include "service-identity.dropInputs" (dict "name" "transform/cw_k8s_ci_v0_drop_service_identity_inputs") | nindent 2 }}

  transform/cw_k8s_ci_v0_set_component:
    error_mode: ignore
    metric_statements:
      - context: datapoint
        statements:
          - set(attributes["component"], "apiserver")

  transform/cw_k8s_ci_v0_promote_component:
    error_mode: ignore
    metric_statements:
      - context: datapoint
        statements:
          - set(resource.attributes["k8s.component.name"], attributes["component"])

  resourcedetection/cw_k8s_ci_v0:
    {{- if eq .Values.k8sMode "AKS" }}
    detectors: [aks, azure]
    aks:
      resource_attributes:
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        k8s.cluster.name: { enabled: false }
    azure:
      resource_attributes:
        azure.resourcegroup.name: { enabled: true }
        azure.vm.name: { enabled: false }
        azure.vm.scaleset.name: { enabled: false }
        azure.vm.size: { enabled: false }
        cloud.account.id: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        cloud.region: { enabled: true }
        host.id: { enabled: false }
        host.name: { enabled: false }
    {{- else if eq .Values.k8sMode "GKE" }}
    detectors: [gcp]
    gcp:
      resource_attributes:
        cloud.account.id: { enabled: true }
        cloud.availability_zone: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.provider: { enabled: true }
        cloud.region: { enabled: true }
        host.id: { enabled: false }
        host.name: { enabled: false }
        k8s.cluster.name: { enabled: false }
    {{- else }}
    detectors: [eks, ec2]
    ec2:
      resource_attributes:
        host.id: { enabled: false }
        host.type: { enabled: false }
        host.name: { enabled: false }
        host.image.id: { enabled: false }
        cloud.provider: { enabled: true }
        cloud.platform: { enabled: true }
        cloud.region: { enabled: true }
        cloud.availability_zone: { enabled: true }
        cloud.account.id: { enabled: true }
    {{- end }}

  nodemetadataenricher/cw_k8s_ci_v0: {}

  transform/cw_k8s_ci_v0_clear_schema_url:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          - set(resource.schema_url, "")

  # A pod's topology labels (copied from its node) are its region and zone. The zone replaces a detected one,
  # which on the cluster scraper is the scraper's own.
  transform/cw_k8s_ci_v0_pod_topology:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          - set(resource.attributes["cloud.region"], resource.attributes["k8s.pod.label.topology.kubernetes.io/region"]) where resource.attributes["cloud.region"] == nil and resource.attributes["k8s.pod.label.topology.kubernetes.io/region"] != nil
          # Skip digit-only values: on AKS nodes outside availability zones, the zone label holds the fault domain (0, 1, ...), not a zone.
          - set(resource.attributes["cloud.availability_zone"], resource.attributes["k8s.pod.label.topology.kubernetes.io/zone"]) where resource.attributes["k8s.pod.label.topology.kubernetes.io/zone"] != nil and not IsMatch(resource.attributes["k8s.pod.label.topology.kubernetes.io/zone"], "^[0-9]+$")

  awsattributelimit/cw_k8s_ci_v0:
    max_total_attributes: 150
    {{- $labelRemovals := include "otel-container-insights.labelRemovals" (dict "Values" .Values) | fromJson }}
    {{- with $labelRemovals.prefixes }}
    unconditional_removal_prefixes:
      {{- range . }}
      - {{ . | quote }}
      {{- end }}
    {{- end }}
    {{- with $labelRemovals.keys }}
    unconditional_removal_keys:
      {{- range . }}
      - {{ . | quote }}
      {{- end }}
    {{- end }}

  {{- if include "otel-container-insights.metricsLabelFilterEnabled" . }}

  {{- include "otel-container-insights.metricsLabelFilter" . | nindent 2 }}
  {{- end }}

  {{- if include "otel-container-insights.metricNamesFilterEnabled" . }}

  {{- include "otel-container-insights.metricNamesFilter" . | nindent 2 }}
  {{- end }}

  transform/cw_k8s_ci_v0_set_cloud_resource_id:
    error_mode: ignore
    metric_statements:
      - context: resource
        statements:
          {{- if eq .Values.k8sMode "AKS" }}
          {{/* azure.resourcegroup.name is the node's group, not the cluster's: AKS nodes live in an
               auto-generated MC_<clusterResourceGroup>_<cluster>_<region> group. */}}
          - set(resource.attributes["_tmp.azure.resourcegroup.name"], resource.attributes["azure.resourcegroup.name"])
            where resource.attributes["azure.resourcegroup.name"] != nil
          - replace_pattern(resource.attributes["_tmp.azure.resourcegroup.name"], "^MC_(.+)_{{ .Values.clusterName }}_[^_]+$", "$$$1")
          - set(resource.attributes["cloud.resource_id"], Concat(["/subscriptions/", resource.attributes["cloud.account.id"], "/resourceGroups/", resource.attributes["_tmp.azure.resourcegroup.name"], "/providers/Microsoft.ContainerService/managedClusters/", resource.attributes["k8s.cluster.name"]], ""))
            where resource.attributes["cloud.account.id"] != nil and resource.attributes["_tmp.azure.resourcegroup.name"] != nil and resource.attributes["k8s.cluster.name"] != nil
          - delete_key(resource.attributes, "_tmp.azure.resourcegroup.name")
          {{- else if eq .Values.k8sMode "GKE" }}
          {{/* GKE full resource name: zones/<zone> (zonal) or locations/<region> (regional). */}}
          - set(resource.attributes["cloud.resource_id"], Concat(["//container.googleapis.com/projects/", resource.attributes["cloud.account.id"], "/zones/", resource.attributes["cloud.availability_zone"], "/clusters/", resource.attributes["k8s.cluster.name"]], ""))
            where resource.attributes["cloud.account.id"] != nil and resource.attributes["cloud.availability_zone"] != nil and resource.attributes["k8s.cluster.name"] != nil
          - set(resource.attributes["cloud.resource_id"], Concat(["//container.googleapis.com/projects/", resource.attributes["cloud.account.id"], "/locations/", resource.attributes["cloud.region"], "/clusters/", resource.attributes["k8s.cluster.name"]], ""))
            where resource.attributes["cloud.resource_id"] == nil and resource.attributes["cloud.account.id"] != nil and resource.attributes["cloud.region"] != nil and resource.attributes["k8s.cluster.name"] != nil
          {{- else }}
          - set(resource.attributes["cloud.resource_id"], Concat(["arn:aws:eks:", resource.attributes["cloud.region"], ":", resource.attributes["cloud.account.id"], ":cluster/", resource.attributes["k8s.cluster.name"]], ""))
            where resource.attributes["cloud.region"] != nil and resource.attributes["cloud.account.id"] != nil and resource.attributes["k8s.cluster.name"] != nil
          {{- end }}

  batch/cw_k8s_ci_v0_cwotel:
    send_batch_size: 500
    send_batch_max_size: 500
    timeout: 10s

exporters:
  otlphttp/cw_k8s_ci_v0_cwotel:
    endpoint: {{ if .Values.otelContainerInsights.cloudwatchMetricsEndpoint }}{{ .Values.otelContainerInsights.cloudwatchMetricsEndpoint | quote }}{{ else }}"https://monitoring.{{ .Values.region }}.amazonaws.com:443"{{ end }}
    tls:
      insecure: false
    auth:
      authenticator: sigv4auth/cw_k8s_ci_v0_cwotel
    # Byte-bounded queue, see "Memory bounds" in _otel-shared.tpl.
    write_buffer_size: 65536
    sending_queue:
      sizer: bytes
      queue_size: 16777216

{{- if dig "enabled" false (.Values.otelPrometheusMonitor | default dict) }}
  # ServiceMonitor/PodMonitor series always go to the regional endpoint;
  # otelContainerInsights.cloudwatchMetricsEndpoint applies to Container Insights only.
  otlphttp/cw_k8s_ci_v0_prometheuscr:
    endpoint: "https://monitoring.{{ .Values.region }}.amazonaws.com:443"
    tls:
      insecure: false
    auth:
      authenticator: sigv4auth/cw_k8s_ci_v0_cwotel
    # Byte-bounded queue, see "Memory bounds" in _otel-shared.tpl.
    write_buffer_size: 65536
    sending_queue:
      sizer: bytes
      queue_size: 16777216
{{- end }}

service:
  # Pin internal self-telemetry off. Without this the collector falls back to its
  # built-in default (metrics level Normal + a Prometheus reader on localhost:8888),
  # which collides with the co-scheduled node DaemonSet agent on the node's :8888.
  telemetry:
    metrics:
      level: none
  extensions:
    - sigv4auth/cw_k8s_ci_v0_cwotel
    - nodemetadatacache/cw_k8s_ci_v0
  pipelines:
    metrics/cw_k8s_ci_v0_apiserver:
      receivers: [prometheus/cw_k8s_ci_v0_apiserver]
      processors:
        - filter/cw_k8s_ci_v0_scrape_metadata
        - transform/cw_k8s_ci_v0_drop_deprecated_semconv
        - transform/cw_k8s_ci_v0_set_unit
        - metricstarttime/cw_k8s_ci_v0
        - transform/cw_k8s_ci_v0_apiserver_extract_version
        - filter/cw_k8s_ci_v0_apiserver_build_info
        - transform/cw_k8s_ci_v0_set_scope_apiserver
        - transform/cw_k8s_ci_v0_apiserver_cleanup_version
        - transform/cw_k8s_ci_v0_set_cluster_name
        - transform/cw_k8s_ci_v0_set_component
        - transform/cw_k8s_ci_v0_promote_component
        - resourcedetection/cw_k8s_ci_v0
        - transform/cw_k8s_ci_v0_clear_schema_url
        - transform/cw_k8s_ci_v0_set_cloud_resource_id
        {{- if include "otel-container-insights.metricsLabelFilterEnabled" . }}
        - transform/cw_k8s_ci_v0_metrics_labels
        {{- end }}
        - awsattributelimit/cw_k8s_ci_v0
        {{- if include "otel-container-insights.metricNamesFilterEnabled" . }}
        - filter/cw_k8s_ci_v0_metric_names
        {{- end }}
        - batch/cw_k8s_ci_v0_cwotel
      exporters:
        - otlphttp/cw_k8s_ci_v0_cwotel
{{- if .Values.kubeStateMetrics.enabled }}
    metrics/cw_k8s_ci_v0_kube_state_metrics:
      receivers: [prometheus/cw_k8s_ci_v0_kube_state_metrics]
      processors:
        - filter/cw_k8s_ci_v0_scrape_metadata
        - transform/cw_k8s_ci_v0_drop_deprecated_semconv
        - transform/cw_k8s_ci_v0_set_unit
        - metricstarttime/cw_k8s_ci_v0
        - transform/cw_k8s_ci_v0_set_scope_kube_state_metrics
        - transform/cw_k8s_ci_v0_set_cluster_name
        - transform/cw_k8s_ci_v0_ksm_clean_resource
        - groupbyattrs/cw_k8s_ci_v0_ksm
        - transform/cw_k8s_ci_v0_ksm_promote
        {{- if include "otel-container-insights.metricsNamespaceFilterEnabled" . }}
        - filter/cw_k8s_ci_v0_metrics_namespaces
        {{- end }}
        - k8sattributes/cw_k8s_ci_v0_pod
        - k8sattributes/cw_k8s_ci_v0_node
        - transform/cw_k8s_ci_v0_set_workload
        - resourcedetection/cw_k8s_ci_v0
        - nodemetadataenricher/cw_k8s_ci_v0
        - transform/cw_k8s_ci_v0_clear_schema_url
        - transform/cw_k8s_ci_v0_set_cloud_resource_id
        - transform/cw_k8s_ci_v0_ksm_zone
        # After resourcedetection, which sets the cloud.platform that
        # deployment.environment.name is built from.
        - transform/cw_k8s_ci_v0_service_identity
        - transform/cw_k8s_ci_v0_pod_topology
        {{- if include "otel-container-insights.metricsLabelFilterEnabled" . }}
        - transform/cw_k8s_ci_v0_metrics_labels
        {{- end }}
        - awsattributelimit/cw_k8s_ci_v0
        {{- if include "otel-container-insights.metricNamesFilterEnabled" . }}
        - filter/cw_k8s_ci_v0_metric_names
        {{- end }}
        - batch/cw_k8s_ci_v0_cwotel
      exporters:
        - otlphttp/cw_k8s_ci_v0_cwotel
{{- end }}

{{- if and .Values.otelContainerInsights.solutions.enabled .Values.otelContainerInsights.solutions.knative.controlPlane.enabled }}
    metrics/cw_k8s_ci_v0_knative_controlplane:
      receivers: [prometheus/cw_k8s_ci_v0_knative_controlplane]
      processors:
        - filter/cw_k8s_ci_v0_scrape_metadata
        - filter/cw_k8s_ci_v0_knative_controlplane_keep
        - transform/cw_k8s_ci_v0_drop_deprecated_semconv
        - transform/cw_k8s_ci_v0_set_unit
        - metricstarttime/cw_k8s_ci_v0
        - transform/cw_k8s_ci_v0_set_scope_knative_controlplane
        - transform/cw_k8s_ci_v0_set_cluster_name
        - groupbyattrs/cw_k8s_ci_v0_knative_controlplane
        - transform/cw_k8s_ci_v0_knative_controlplane_promote
        - k8sattributes/cw_k8s_ci_v0_pod
        - transform/cw_k8s_ci_v0_set_workload
        - transform/cw_k8s_ci_v0_drop_service_identity_inputs
        - resourcedetection/cw_k8s_ci_v0_knative_controlplane
        - transform/cw_k8s_ci_v0_clear_schema_url
        - transform/cw_k8s_ci_v0_set_cloud_resource_id
        - transform/cw_k8s_ci_v0_pod_topology
        {{- if include "otel-container-insights.metricsLabelFilterEnabled" . }}
        - transform/cw_k8s_ci_v0_metrics_labels
        {{- end }}
        - awsattributelimit/cw_k8s_ci_v0
        {{- if include "otel-container-insights.metricNamesFilterEnabled" . }}
        - filter/cw_k8s_ci_v0_metric_names
        {{- end }}
        - batch/cw_k8s_ci_v0_cwotel
      exporters:
        - otlphttp/cw_k8s_ci_v0_cwotel
{{- end }}

{{- if dig "enabled" false (.Values.otelPrometheusMonitor | default dict) }}
    metrics/cw_k8s_ci_v0_prometheuscr:
      receivers: [prometheus/cw_k8s_ci_v0_prometheuscr]
      # Central scraper: no per-node (set_node_name/promote_node_name) enrichment, since a
      # single/few consistent-hashing replicas serve the routed monitors (not node-local).
      # Service identity as on the per-node agent: the cluster-wide k8sattributes/cw_k8s_ci_v0_pod
      # finds the scraped pod, and the identity processor runs after resourcedetection.
      # otelFilters namespaces and metricNames apply as on the per-node agent.
      processors:
        - filter/cw_k8s_ci_v0_prometheuscr_scrape_metadata
        - transform/cw_k8s_ci_v0_set_unit
        - metricstarttime/cw_k8s_ci_v0
        - transform/cw_k8s_ci_v0_set_scope_prometheuscr
        - transform/cw_k8s_ci_v0_set_cluster_name
        {{- if include "otel-container-insights.metricsNamespaceFilterEnabled" . }}
        - filter/cw_k8s_ci_v0_metrics_namespaces
        {{- end }}
        - k8sattributes/cw_k8s_ci_v0_pod
        - resourcedetection/cw_k8s_ci_v0
        - transform/cw_k8s_ci_v0_set_cloud_resource_id
        - transform/cw_k8s_ci_v0_clear_schema_url
        - transform/cw_k8s_ci_v0_service_identity
        {{- if include "otel-container-insights.metricsLabelFilterEnabled" . }}
        - transform/cw_k8s_ci_v0_metrics_labels
        {{- end }}
        - awsattributelimit/cw_k8s_ci_v0
        {{- if include "otel-container-insights.metricNamesFilterEnabled" . }}
        - filter/cw_k8s_ci_v0_metric_names
        {{- end }}
        - batch/cw_k8s_ci_v0_cwotel
      exporters:
        - otlphttp/cw_k8s_ci_v0_prometheuscr
{{- end }}

{{- if and .Values.otelContainerInsights.solutions.enabled .Values.otelContainerInsights.solutions.karpenter.enabled }}
    metrics/cw_k8s_ci_v0_karpenter:
      receivers: [prometheus/cw_k8s_ci_v0_karpenter]
      processors:
        - filter/cw_k8s_ci_v0_scrape_metadata
        - transform/cw_k8s_ci_v0_drop_deprecated_semconv
        - transform/cw_k8s_ci_v0_set_unit
        - metricstarttime/cw_k8s_ci_v0
        - transform/cw_k8s_ci_v0_set_scope_karpenter
        - transform/cw_k8s_ci_v0_set_cluster_name
        - groupbyattrs/cw_k8s_ci_v0_karpenter
        - transform/cw_k8s_ci_v0_karpenter_promote
        - k8sattributes/cw_k8s_ci_v0_pod
        - transform/cw_k8s_ci_v0_set_workload
        - transform/cw_k8s_ci_v0_drop_service_identity_inputs
        - resourcedetection/cw_k8s_ci_v0_karpenter
        - transform/cw_k8s_ci_v0_clear_schema_url
        - transform/cw_k8s_ci_v0_set_cloud_resource_id
        - transform/cw_k8s_ci_v0_pod_topology
        {{- if include "otel-container-insights.metricsLabelFilterEnabled" . }}
        - transform/cw_k8s_ci_v0_metrics_labels
        {{- end }}
        - awsattributelimit/cw_k8s_ci_v0
        {{- if include "otel-container-insights.metricNamesFilterEnabled" . }}
        - filter/cw_k8s_ci_v0_metric_names
        {{- end }}
        - batch/cw_k8s_ci_v0_cwotel
      exporters:
        - otlphttp/cw_k8s_ci_v0_cwotel
{{- end }}
{{- if and .Values.otelContainerInsights.solutions.enabled .Values.otelContainerInsights.solutions.keda.enabled }}
    metrics/cw_k8s_ci_v0_keda:
      receivers: [prometheus/cw_k8s_ci_v0_keda]
      processors:
        - filter/cw_k8s_ci_v0_scrape_metadata
        - filter/cw_k8s_ci_v0_keda_drop_non_keda
        - transform/cw_k8s_ci_v0_drop_deprecated_semconv
        - transform/cw_k8s_ci_v0_set_unit
        - metricstarttime/cw_k8s_ci_v0
        - transform/cw_k8s_ci_v0_set_scope_keda
        - transform/cw_k8s_ci_v0_set_cluster_name
        - groupbyattrs/cw_k8s_ci_v0_keda
        - transform/cw_k8s_ci_v0_keda_promote
        - k8sattributes/cw_k8s_ci_v0_pod
        - transform/cw_k8s_ci_v0_set_workload
        - transform/cw_k8s_ci_v0_drop_service_identity_inputs
        - resourcedetection/cw_k8s_ci_v0_keda
        - transform/cw_k8s_ci_v0_clear_schema_url
        - transform/cw_k8s_ci_v0_set_cloud_resource_id
        - transform/cw_k8s_ci_v0_pod_topology
        {{- if include "otel-container-insights.metricsLabelFilterEnabled" . }}
        - transform/cw_k8s_ci_v0_metrics_labels
        {{- end }}
        - awsattributelimit/cw_k8s_ci_v0
        {{- if include "otel-container-insights.metricNamesFilterEnabled" . }}
        - filter/cw_k8s_ci_v0_metric_names
        {{- end }}
        - batch/cw_k8s_ci_v0_cwotel
      exporters:
        - otlphttp/cw_k8s_ci_v0_cwotel
{{- end }}

{{- if and .Values.otelContainerInsights.solutions.enabled .Values.otelContainerInsights.solutions.kserve.controlPlane.enabled }}
    metrics/cw_k8s_ci_v0_kserve_controlplane:
      receivers: [prometheus/cw_k8s_ci_v0_kserve_controlplane]
      processors:
        - filter/cw_k8s_ci_v0_scrape_metadata
        - filter/cw_k8s_ci_v0_kserve_controlplane_keep
        - transform/cw_k8s_ci_v0_drop_deprecated_semconv
        - transform/cw_k8s_ci_v0_set_unit
        - metricstarttime/cw_k8s_ci_v0
        - transform/cw_k8s_ci_v0_set_scope_kserve_controlplane
        - transform/cw_k8s_ci_v0_set_cluster_name
        - groupbyattrs/cw_k8s_ci_v0_kserve_controlplane
        - transform/cw_k8s_ci_v0_kserve_controlplane_promote
        - k8sattributes/cw_k8s_ci_v0_pod
        - transform/cw_k8s_ci_v0_set_workload
        - transform/cw_k8s_ci_v0_drop_service_identity_inputs
        - resourcedetection/cw_k8s_ci_v0_kserve_controlplane
        - transform/cw_k8s_ci_v0_clear_schema_url
        - transform/cw_k8s_ci_v0_set_cloud_resource_id
        - transform/cw_k8s_ci_v0_pod_topology
        {{- if include "otel-container-insights.metricsLabelFilterEnabled" . }}
        - transform/cw_k8s_ci_v0_metrics_labels
        {{- end }}
        - awsattributelimit/cw_k8s_ci_v0
        {{- if include "otel-container-insights.metricNamesFilterEnabled" . }}
        - filter/cw_k8s_ci_v0_metric_names
        {{- end }}
        - batch/cw_k8s_ci_v0_cwotel
      exporters:
        - otlphttp/cw_k8s_ci_v0_cwotel
{{- end }}

{{- end -}}

