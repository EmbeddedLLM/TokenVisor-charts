# RKE2 Cluster Setup

This guide provides a production-oriented cluster bootstrap path for TokenVisor using **RKE2 + Cilium + Gateway API**.

This recipe targets RKE2 `v1.36.6+rke2r1` and its bundled Cilium `1.20.4`. Verify the Cilium rollout and Gateway on your target environment. [RKE2 release components](https://docs.rke2.io/release-notes/v1.36.X)

## Scope

This guide covers base Kubernetes cluster setup only. After finishing this guide, continue with:

1. Apply node-level prerequisites from `docs/HOST_SETUP.md`
2. `docs/OPERATORS.md`
3. `docs/STORAGE.md`
4. `docs/SECRETS.md`
5. Install the chart from `README.md`

## 1) Install RKE2

On the first server/control-plane node:

```bash
sudo apt update && sudo apt upgrade -y
curl -sfL https://get.rke2.io | sudo INSTALL_RKE2_VERSION="v1.36.6+rke2r1" sh -
```

## 2) Configure RKE2 Server

Create `/etc/rancher/rke2/config.yaml`:

```bash
sudo mkdir -p /etc/rancher/rke2
sudo nano /etc/rancher/rke2/config.yaml
```

Example:

```yaml
tls-san:
  - "<API_IP_OR_DNS>"
cni:
  - multus
  - cilium
ingress-controller: none
disable-kube-proxy: true
embedded-registry: true
supervisor-metrics: true
```

## 3) Configure the Bundled Cilium Chart

Create `/var/lib/rancher/rke2/server/manifests/rke2-cilium-config.yaml`:

```bash
sudo mkdir -p /var/lib/rancher/rke2/server/manifests
sudo nano /var/lib/rancher/rke2/server/manifests/rke2-cilium-config.yaml
```

```yaml
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: rke2-cilium
  namespace: kube-system
spec:
  valuesContent: |-
    kubeProxyReplacement: true
    operator:
      replicas: 1
    k8sServiceHost: "localhost"
    k8sServicePort: "6443"
    localRedirectPolicy: true
    gatewayAPI:
      enabled: true
      gatewayClass:
        create: false
    cni:
      exclusive: false
    hubble:
      enabled: true
      relay:
        enabled: true
      ui:
        enabled: true
```

One Cilium operator replica fits the first server. After a second eligible node joins, remove the `operator.replicas: 1` override to use the packaged multi-node default.

With `gatewayClass.create: false`, the TokenVisor platform helper creates `GatewayClass/cilium` after the CRDs are installed.

Optional CoreDNS tuning (only if validated for your RKE2 version):

```yaml
apiVersion: helm.cattle.io/v1
kind: HelmChartConfig
metadata:
  name: rke2-coredns
  namespace: kube-system
spec:
  valuesContent: |-
    nodelocal:
      enabled: true
      use_cilium_lrp: true
```

## 4) Start RKE2

```bash
sudo systemctl enable rke2-server.service
sudo systemctl start rke2-server.service
```

Run the following Kubernetes commands from an administrator shell on the server with read access to the RKE2 admin kubeconfig. If needed, open that shell with `sudo -i`.

```bash
export PATH="/var/lib/rancher/rke2/bin:$PATH"
export KUBECONFIG=/etc/rancher/rke2/rke2.yaml
kubectl version
```

## 5) Install Gateway API CRDs

Install the Gateway API v1.6.3 Standard CRDs once the Kubernetes API is available.

```bash
kubectl apply --server-side \
  -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.3/standard-install.yaml
```

Check that the node and the Cilium agent, Envoy, and operator Pods are Ready.

```bash
kubectl get nodes
kubectl -n kube-system get pods | grep cilium
```

The [platform prerequisites](../README.md#3-run-platform-prerequisites) in the chart install guide create `GatewayClass/cilium` and check its acceptance.

### Recover Gateway startup

RKE2 can start the Cilium operator before the Gateway API CRDs exist. The operator checks for the CRDs at startup and skips the Gateway controller if it cannot find them.

If `GatewayClass/cilium` stays unaccepted or a Gateway stays unprogrammed, check the operator logs.

```bash
kubectl -n kube-system logs deployment/cilium-operator
```

If the logs show `Required GatewayAPI resources are not found`, restart the operator after the CRDs are installed so it can discover them.

```bash
kubectl -n kube-system rollout restart deployment/cilium-operator
kubectl -n kube-system rollout status deployment/cilium-operator --timeout=180s
kubectl get gatewayclass cilium
```

For an existing Gateway, run `kubectl get gateway -A` and check the `PROGRAMMED` column.

[Gateway API startup check](https://github.com/cilium/cilium/blob/v1.20.4/operator/pkg/gateway-api/cell.go#L129-L155)

## 6) Optional: GPU Operator Setup For SkyPilot

If SkyPilot will run GPU workloads, install the vendor GPU runtime/operator path before deploying workloads.

### NVIDIA nodes

Create `/var/lib/rancher/rke2/server/manifests/rke2-gpu-operator-config.yaml`:

```yaml
apiVersion: helm.cattle.io/v1
kind: HelmChart
metadata:
  name: gpu-operator
  namespace: kube-system
spec:
  chart: gpu-operator
  createNamespace: true
  repo: https://helm.ngc.nvidia.com/nvidia
  set:
    global.clusterCIDR: 10.42.0.0/16
    global.clusterCIDRv4: 10.42.0.0/16
    global.clusterDNS: 10.43.0.10
    global.clusterDomain: cluster.local
    global.rke2DataDir: /var/lib/rancher/rke2
    global.serviceCIDR: 10.43.0.0/16
    global.systemDefaultIngressClass: ingress-nginx
  targetNamespace: gpu-operator
  valuesContent: |-
    toolkit:
      env:
      - name: CONTAINERD_SOCKET
        value: /run/k3s/containerd/containerd.sock
    driver:
      enabled: false
    migManager:
      enabled: false
```

Note: If you disable driver install in GPU Operator, make sure NVIDIA drivers are already installed on nodes.

### AMD nodes

Install AMD GPU Operator for Kubernetes, then verify resources:

```bash
kubectl get nodes -o custom-columns=NAME:.metadata.name,AMD_GPU:.status.allocatable.amd\\.com/gpu
```

### Intel nodes

Supported GPUs: Arc Pro B60 (`Intel-Arc-Pro-B60`, 24 GiB) and Arc Pro B70 (`Intel-Arc-Pro-B70`, 32 GiB), using the `xe` driver. See `docs/GPU.md` for full details and limitations.

1. On each Intel GPU node, install a kernel, firmware, and `xe` host driver that support the GPU. Neither RKE2 nor the helper installs host drivers. Confirm the GPU is bound to `xe` and the device nodes exist:

```bash
lspci -nnk | grep -A3 -Ei 'VGA|Display'
ls -l /dev/dri
```

2. Install cert-manager, Node Feature Discovery, the Intel Device Plugin Operator, the GPU plugin, and XPUMD. Run the helper from `charts/tokenvisor`:

```bash
./bin/tokenvisor-prereqs gpu intel --apply
```

Or install manually with Helm, from the repository root:

```bash
helm repo add jetstack https://charts.jetstack.io
helm repo add nfd https://kubernetes-sigs.github.io/node-feature-discovery/charts
helm repo add intel https://intel.github.io/helm-charts/
helm repo update

helm upgrade --install --wait cert-manager jetstack/cert-manager \
  --namespace cert-manager --create-namespace \
  --version v1.21.3 --set crds.enabled=true
helm upgrade --install nfd nfd/node-feature-discovery \
  --namespace node-feature-discovery --create-namespace --version 0.19.0
helm upgrade --install dp-operator intel/intel-device-plugins-operator \
  --namespace inteldeviceplugins-system --create-namespace --version 0.37.0
helm upgrade --install gpu-plugin intel/intel-device-plugins-gpu \
  --namespace inteldeviceplugins-system --version 0.37.0 \
  --set nodeFeatureRule=true \
  --set enableMonitoring=true \
  --set sharedDevNum=1

helm upgrade --install intel-xpumd oci://ghcr.io/intel/xpumanager/charts/xpumd \
  --namespace intel-xpumd --create-namespace \
  --version 2.2.0 \
  -f charts/tokenvisor/files/intel/intel-xpumd-values.yaml \
  --wait --timeout 5m
```

Keep `sharedDevNum=1` so the advertised GPU count matches the physical devices.

3. Verify node labels, allocatable GPUs, and pods:

```bash
kubectl get nodes -L intel.feature.node.kubernetes.io/gpu,gpu.intel.com/product
kubectl get nodes -o 'custom-columns=NAME:.metadata.name,INTEL_GPU:.status.allocatable.gpu\.intel\.com/xe,MONITORING:.status.allocatable.gpu\.intel\.com/monitoring'
kubectl get pods -n inteldeviceplugins-system -o wide
kubectl get pods -n intel-xpumd -o wide
```

Each Intel node should show `gpu.intel.com/product` as `Arc_Pro_B60` or `Arc_Pro_B70`, and a non-zero `gpu.intel.com/xe` count.

## 7) Add Additional RKE2 Nodes

On a new server or agent node:

1. Install the same RKE2 version as the first server. Set `rke2_type=server` for a server or `rke2_type=agent` for a worker.

   ```bash
   rke2_version='v1.36.6+rke2r1'
   rke2_type='<server-or-agent>'
   curl -sfL https://get.rke2.io | sudo \
     INSTALL_RKE2_VERSION="$rke2_version" INSTALL_RKE2_TYPE="$rke2_type" sh -
   ```

2. Create `/etc/rancher/rke2/config.yaml` with:

```yaml
server: https://<EXISTING_SERVER_OR_LB>:9345
token: <NODE_TOKEN_FROM_EXISTING_SERVER>
```

3. On additional servers, use the same cluster-wide settings as the first server, including `cni`, `ingress-controller` and `disable-kube-proxy`. Start the node service:

- Server node: `sudo systemctl enable --now rke2-server.service`
- Agent node: `sudo systemctl enable --now rke2-agent.service`

Get token from existing server:

```bash
sudo cat /var/lib/rancher/rke2/server/node-token
```

## 8) Storage Notes (OpenEBS / local-path)

RKE2 still needs a storage provisioner for dynamic PVCs.

### Production path: OpenEBS / Mayastor

If you use replicated OpenEBS storage (`openebs-three-replica`), ensure worker/storage nodes are prepared (HugePages, NVMe-TCP, node labels, DiskPools). Then follow `docs/STORAGE.md` for chart values.

### Dev path: local-path-provisioner

Install local-path-provisioner:

```bash
kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.34/deploy/local-path-storage.yaml
```

Verify storage classes:

```bash
kubectl get storageclass
```

If `local-path` is not the default class in your cluster, set chart values explicitly.

## 9) Continue TokenVisor Install

After cluster setup is done:

1. Install operators and CRDs from `docs/OPERATORS.md`
2. Prepare storage from `docs/STORAGE.md`
3. Create app secrets from `docs/SECRETS.md`
4. Install chart from `README.md`
5. Configure web access, gateway exposure, TLS from `docs/NETWORK.md`
