# GPU Setup (NVIDIA, AMD, and Intel)

> **Recommended path:** `./bin/tokenvisor-prereqs gpu nvidia --apply`, `./bin/tokenvisor-prereqs gpu amd --apply`, or `./bin/tokenvisor-prereqs gpu intel --apply`
>
> See [PREREQS_HELPER.md](PREREQS_HELPER.md) for all helper options. The manual steps below are for customization beyond the helper defaults.

Use this guide when SkyPilot or llm-d will run GPU workloads. Install the vendor paths needed by your cluster.

## Scope

This guide covers:

1. NVIDIA GPU Operator path
2. AMD GPU Operator path
3. Intel Device Plugin Operator and XPUMD path
4. Post-install verification

## NVIDIA Path (GPU Operator)

Install NVIDIA GPU Operator:

```bash
helm repo add nvidia https://helm.ngc.nvidia.com/nvidia
helm repo update
helm install nvidia-gpu-operator \
  --namespace nvidia-gpu-operator nvidia/gpu-operator \
  --set driver.enabled=false \
  --set toolkit.enabled=false \
  --set migManager.enabled=false \
  --create-namespace
```

Notes:

1. If `driver.enabled=false`, NVIDIA drivers must already be installed on nodes.
2. Some environments also require `nvidia-fabric-manager`.

## AMD Path (GPU Operator)

AMD operator requires cert-manager first.

Use the existing cert-manager installation if it supports Kubernetes 1.36. On a fresh cluster without cert-manager, install it first:

```bash
helm repo add jetstack https://charts.jetstack.io --force-update
helm install cert-manager jetstack/cert-manager \
  --namespace cert-manager \
  --create-namespace \
  --version v1.21.3 \
  --set crds.enabled=true
```

Create metrics exporter config (equivalent to `k8s/manifest/amd-metrics-exporter-config.yaml`) and apply:

```bash
cat <<'YAML' > amd-metrics-exporter-config.yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: amd-metrics-exporter-config
  namespace: amd-gpu-operator
data:
  config.json: |
    {
      "GPUConfig": {
        "Fields": [
          "GPU_PACKAGE_POWER",
          "GPU_JUNCTION_TEMPERATURE",
          "GPU_MEMORY_TEMPERATURE",
          "GPU_GFX_ACTIVITY",
          "GPU_UMC_ACTIVITY",
          "PCIE_SPEED",
          "PCIE_MAX_SPEED",
          "PCIE_BANDWIDTH",
          "GPU_ENERGY_CONSUMED",
          "GPU_CLOCK",
          "GPU_TOTAL_VRAM",
          "GPU_FREE_VRAM",
          "GPU_USED_VRAM"
        ],
        "Labels": [
          "GPU_UUID",
          "SERIAL_NUMBER",
          "GPU_ID",
          "POD",
          "CARD_SERIES",
          "CARD_MODEL",
          "CARD_VENDOR",
          "DRIVER_VERSION",
          "VBIOS_VERSION",
          "HOSTNAME"
        ]
      }
    }
YAML

kubectl create ns amd-gpu-operator
kubectl apply -f amd-metrics-exporter-config.yaml -n amd-gpu-operator
```

Install AMD GPU Operator:

```bash
helm repo add rocm https://rocm.github.io/gpu-operator
helm repo update
helm install amd-gpu-operator \
  --namespace amd-gpu-operator rocm/gpu-operator-charts \
  --set deviceConfig.spec.testRunner.enable=true \
  --set deviceConfig.spec.metricsExporter.config.name=amd-metrics-exporter-config
```

Optional for AMD vGPU environments:

```bash
helm upgrade --install amd-gpu-operator \
  --namespace amd-gpu-operator rocm/gpu-operator-charts \
  --set deviceConfig.spec.testRunner.enable=true \
  --set deviceConfig.spec.metricsExporter.config.name=amd-metrics-exporter-config \
  --set-json 'deviceConfig.spec.selector={"feature.node.kubernetes.io/amd-gpu":null,"feature.node.kubernetes.io/amd-vgpu":"true"}'
```

## Intel Path (Device Plugin Operator and XPUMD)

### Prerequisites

TokenVisor currently supports these Intel accelerators with the `xe` driver:

| GPU         | TokenVisor accelerator name | `gpu.intel.com/product` label | VRAM   |
| ----------- | --------------------------- | ----------------------------- | ------ |
| Arc Pro B60 | `Intel-Arc-Pro-B60`         | `Arc_Pro_B60`                 | 24 GiB |
| Arc Pro B70 | `Intel-Arc-Pro-B70`         | `Arc_Pro_B70`                 | 32 GiB |

1. Install a kernel, firmware, and Intel `xe` host driver that support your GPU before installing the Kubernetes components. The helper does not install host drivers.

2. Confirm that `/dev/dri/card*` and `/dev/dri/renderD*` exist on each Intel GPU node and that the GPU is bound to `xe`:

   ```bash
   lspci -nnk | grep -A3 -Ei 'VGA|Display'
   ls -l /dev/dri
   ```

This integration expects `gpu.intel.com/xe` and one supported product label per node. Legacy `gpu.intel.com/i915`, mixed Intel GPU models on one node, and shared GPU slots are outside this setup. Keep `sharedDevNum=1` so the advertised GPU count represents physical devices.

### Install with the helper

Run from `charts/tokenvisor`:

```bash
./bin/tokenvisor-prereqs gpu intel --apply
```

The helper reuses an installed cert-manager that serves the established `v1` APIs. If cert-manager is absent, the helper installs cert-manager `v1.21.3`. The helper installs Node Feature Discovery (NFD) `0.19.0` only when the Helm release `nfd` in namespace `node-feature-discovery` is absent, and it does not change an existing release. An NFD installation under a different release name needs operator review before you run this command.

It then installs or upgrades:

- `dp-operator` and `gpu-plugin`, chart version `0.37.0`, in `inteldeviceplugins-system`.
- Intel NodeFeatureRules (`nodeFeatureRule=true`) and monitoring access (`enableMonitoring=true`), with `sharedDevNum=1`.
- Official XPUMD chart `2.2.0`, release `intel-xpumd`, in namespace `intel-xpumd`, using [the bundled values](../files/intel/intel-xpumd-values.yaml).

Customize namespaces or supply additional **XPUMD chart values**:

```bash
./bin/tokenvisor-prereqs gpu intel \
  --namespace inteldeviceplugins-system \
  --monitoring-namespace intel-xpumd \
  --values .local/xpumd-overrides.yaml \
  --apply
```

`--values` configures XPUMD, not the TokenVisor chart. Existing Intel releases use `--reuse-values`; the bundled values, optional overrides, and explicit plugin settings still take precedence.

For the equivalent manual Helm commands, see [Intel nodes](RKE2.md#intel-nodes) in the RKE2 guide.

### Intel metrics in TokenVisor

With `victoriametrics.enabled=true` and the VictoriaMetrics operator CRDs installed, TokenVisor automatically creates the Intel `VMPodScrape` alongside the AMD and NVIDIA scrapes. No separate Intel scrape override is needed. It discovers pods labeled `app.kubernetes.io/name: xpumd` across all namespaces, regardless of Helm release name, and scrapes `/metrics` on port `http` every `15s`. If XPUMD is not installed, the scrape has no matching targets.

The scrape sets `job=intel-xpumd` and attaches the Kubernetes node name as `node`. Keep these labels: the API uses them to query Intel metrics and associate GPUs with replicas.

### Verify Intel setup

Check node labels and allocatable resources:

```bash
kubectl get nodes -L intel.feature.node.kubernetes.io/gpu,gpu.intel.com/product
kubectl get nodes -o 'custom-columns=NAME:.metadata.name,INTEL_GPU:.status.allocatable.gpu\.intel\.com/xe,MONITORING:.status.allocatable.gpu\.intel\.com/monitoring'
kubectl get pods -n inteldeviceplugins-system -o wide
kubectl get pods -n intel-xpumd -o wide
kubectl get vmpodscrape intel-xpumd -n tokenvisor
```

Each supported node should have the expected product label, `intel.feature.node.kubernetes.io/gpu=true`, and a positive `gpu.intel.com/xe` count. Plugin and XPUMD pods should be Ready on those nodes.

GPU metric availability depends on the hardware and driver stack; see [XPUMD's metrics documentation](https://github.com/intel/xpumanager/blob/main/xpumd/README.md#metrics). Intel memory clock is intentionally omitted from TokenVisor's queries for the current XPUMD runtime.

## Verify GPU Setup

NVIDIA resource check:

```bash
kubectl get nodes -o custom-columns=NAME:.metadata.name,NVIDIA_GPU:.status.allocatable.nvidia\\.com/gpu
```

AMD resource check:

```bash
kubectl get nodes -o custom-columns=NAME:.metadata.name,AMD_GPU:.status.allocatable.amd\\.com/gpu
```

Intel resource and exporter checks are listed in [Verify Intel setup](#verify-intel-setup).

Operator pod health:

```bash
kubectl get pods -n nvidia-gpu-operator
kubectl get pods -n amd-gpu-operator
```
