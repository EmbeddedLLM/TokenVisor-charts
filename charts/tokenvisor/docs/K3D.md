# k3d Quick Start

This guide creates a three-node development cluster with K3s `v1.36.6+k3s1` and Cilium `1.20.5`.

## Create the cluster

```bash
k3d cluster create tokenvisor \
  --image ghcr.io/k3s-io/k3s:v1.36.6-k3s1 \
  --servers 1 --agents 2 \
  --port "127.0.0.1:8080:8080@server:0" \
  --k3s-arg "--flannel-backend=none@server:*" \
  --k3s-arg "--disable-network-policy@server:*" \
  --k3s-arg "--disable-kube-proxy@server:*" \
  --k3s-arg "--disable=traefik,servicelb@server:*"

kubectl config use-context k3d-tokenvisor
```

For a smaller development cluster, use `--agents 0` and select single-node mode in the chart install guide.

## Install Gateway API and Cilium

Install the [Gateway API CRDs](NETWORK.md#gateway-api-crds), then install the pinned Cilium chart.

```bash
helm repo add cilium https://helm.cilium.io
helm repo update cilium
helm upgrade --install cilium cilium/cilium -n kube-system --version 1.20.5 \
  --set kubeProxyReplacement=true \
  --set-string k8sServiceHost=k3d-tokenvisor-server-0 \
  --set k8sServicePort=6443 \
  --set operator.replicas=1 \
  --set gatewayAPI.enabled=true \
  --set gatewayAPI.hostNetwork.enabled=true
```

## Verify Cilium

```bash
kubectl get nodes
kubectl -n kube-system get pods | grep cilium
kubectl get gatewayclass cilium
```

Continue when all nodes, Cilium agents, Envoy, and operator Pods are `Ready` and `cilium` shows `True` in the `ACCEPTED` column.

## Install TokenVisor and open Studio

For the three-node cluster, label all three local nodes so the chart can spread its replicas across them.

```bash
kubectl --context k3d-tokenvisor label nodes --all node-role.kubernetes.io/control-plane=true --overwrite
```

The cluster has one Kubernetes control plane. The labels allow TokenVisor workloads to run on all three nodes in the chart's default deployment mode.

Continue with the [chart install guide](../README.md#recommended-install-flow). For a one-node cluster, skip the label command and use the [single-node values](SINGLE_NODE.md).

Use the K3s `local-path` StorageClass for SkyPilot and the chart's ReadWriteOnce claims. Run this command at the SkyPilot step of the chart install guide.

```bash
./bin/tokenvisor-prereqs skypilot --sc local-path --apply
```

Set up the required shared model PVC during the storage step. Choose a ReadWriteMany backend from [RWX Model Storage Options](STORAGE.md#rwx-model-storage-options) before building the final values.

Use these overrides in `.local/studio-values.yaml` before building the final install values:

```yaml
clickhouse:
  storageClassName: local-path
cnpg:
  storageClassName: local-path
victoriametrics:
  storageClassName: local-path
victoria-logs-single:
  server:
    persistentVolume:
      storageClassName: local-path
network:
  gateway:
    port: 8080
studio:
  config:
    HOST: "localhost:8080"
    ORIGIN: "http://localhost:8080"
    USE_SECURE_COOKIES: "false"
```

Port 8080 lets Cilium bind the Gateway listener without additional privileges. The port mapping exposes it on the Docker host's loopback interface. Open `http://localhost:8080` after the Gateway is programmed and Studio is ready.
