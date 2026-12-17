ALL_SRC := $(shell find . -name '*.go' -type f | sort)
TOOLS_BIN_DIR := $(abspath ./build/tools)
GOIMPORTS_OPT?= -w

GOCMD=go
HELM=helm
GOIMPORTS = $(TOOLS_BIN_DIR)/goimports
LINTER = $(TOOLS_BIN_DIR)/golangci-lint

.PHONY: all deps tidy helm-lint helm-flag-matrix helm-yaml-injection helm-cert-manager helm-neuron-shape helm-dcgm-aks-shape helm-csi-shape helm-kserve-shape helm-vllm-shape helm-sglang-shape helm-model-server-shape helm-ray-shape helm-knative-shape helm-otel-ci-filters helm-otlp-endpoint helm-availability-zone helm-dcgm-metrics-csv helm-service-identity-exec helm-prometheus-monitor-matrix helm-java-profiling helm-crd-upgrade-job gpu-test-gate check_secrets fmt lint install-goimports install-golangci-lint

all: deps tidy check_secrets fmt lint helm-lint helm-flag-matrix helm-yaml-injection helm-cert-manager helm-neuron-shape helm-dcgm-aks-shape helm-csi-shape helm-kserve-shape helm-vllm-shape helm-sglang-shape helm-model-server-shape helm-ray-shape helm-knative-shape helm-otel-ci-filters helm-otlp-endpoint helm-availability-zone helm-dcgm-metrics-csv helm-service-identity-exec helm-prometheus-monitor-matrix helm-java-profiling helm-crd-upgrade-job gpu-test-gate

install-goimports:
	GOBIN=$(TOOLS_BIN_DIR) go install golang.org/x/tools/cmd/goimports@v0.40.0

install-golangci-lint:
	#Install from source for golangci-lint is not recommended based on https://golangci-lint.run/usage/install/#install-from-source so using binary
	curl -sSfL https://raw.githubusercontent.com/golangci/golangci-lint/master/install.sh | sh -s -- -b $(TOOLS_BIN_DIR) v1.64.2

deps:
	$(GOCMD) mod download
	$(GOCMD) mod verify

tidy:
	$(GOCMD) mod tidy

check_secrets:
	if grep --exclude-dir=build --exclude-dir=vendor -E "(A3T[A-Z0-9]|AKIA|AGPA|AIDA|AROA|AIPA|ANPA|ANVA|ASIA)[A-Z0-9]{16}|(\"')?( AWS|aws|Aws)?_?(SECRET|secret|Secret)?_?(ACCESS|access|Access)?_?(KEY|key|Key)(\"')?\\s*(:|=>|=)\\s*(\"')?[A-Za-z0-9/\\+=]{40}(\"')?" -Rn .; then echo "check_secrets failed"; exit 1; fi;

fmt: install-goimports
	go fmt ./...
	@echo $(ALL_SRC) | xargs -n 10 $(GOIMPORTS) $(GOIMPORTS_OPT)

lint: install-golangci-lint
	${LINTER} run ./...

helm-lint:
	${HELM} lint ./charts/amazon-cloudwatch-observability --set region=test-region --set clusterName=test-cluster

helm-flag-matrix:
	bash charts/amazon-cloudwatch-observability/tests/flag_matrix.sh

helm-yaml-injection:
	bash charts/amazon-cloudwatch-observability/tests/yaml_document_injection.sh

helm-cert-manager:
	bash charts/amazon-cloudwatch-observability/tests/cert_manager.sh

helm-neuron-shape:
	bash charts/amazon-cloudwatch-observability/tests/neuron_pipeline_shape.sh

helm-csi-shape:
	bash charts/amazon-cloudwatch-observability/tests/csi_pipeline_shape.sh

helm-dcgm-aks-shape:
	bash charts/amazon-cloudwatch-observability/tests/dcgm_aks_shape.sh

helm-kserve-shape:
	bash charts/amazon-cloudwatch-observability/tests/kserve_pipeline_shape.sh

helm-vllm-shape:
	bash charts/amazon-cloudwatch-observability/tests/vllm_pipeline_shape.sh

helm-sglang-shape:
	bash charts/amazon-cloudwatch-observability/tests/sglang_pipeline_shape.sh

helm-model-server-shape:
	bash charts/amazon-cloudwatch-observability/tests/model_server_pipeline_shape.sh

helm-ray-shape:
	bash charts/amazon-cloudwatch-observability/tests/ray_pipeline_shape.sh

helm-knative-shape:
	bash charts/amazon-cloudwatch-observability/tests/knative_pipeline_shape.sh

helm-otel-ci-filters:
	bash charts/amazon-cloudwatch-observability/tests/otel_ci_filters.sh

helm-otlp-endpoint:
	bash charts/amazon-cloudwatch-observability/tests/otlp_endpoint.sh

helm-availability-zone:
	bash charts/amazon-cloudwatch-observability/tests/availability_zone.sh

helm-dcgm-metrics-csv:
	bash charts/amazon-cloudwatch-observability/tests/dcgm_metrics_csv.sh

helm-service-identity-exec:
	bash charts/amazon-cloudwatch-observability/tests/service_identity_exec.sh

helm-prometheus-monitor-matrix:
	bash charts/amazon-cloudwatch-observability/tests/prometheus_monitor_matrix.sh

helm-java-profiling:
	bash charts/amazon-cloudwatch-observability/tests/java_profiling.sh

helm-crd-upgrade-job:
	bash charts/amazon-cloudwatch-observability/tests/crd_upgrade_job.sh

gpu-test-gate:
	bash .github/scripts/gpu_test_gate_test.sh
