# INSTALL K3S

> Historical reference. For a fresh install, follow [the current chart guide](../../charts/tokenvisor/README.md#recommended-install-flow).

## System Preparation

```bash
sudo apt update && sudo apt upgrade -y
```

## Install K3S

### Setup K3S Master nodes

```bash
# First Master Node
curl -sfL https://get.k3s.io | INSTALL_K3S_EXEC='--flannel-backend=none --egress-selector-mode=disabled --disable=traefik --disable-network-policy --disable-kube-proxy' sh -s - --cluster-init --tls-san 172.16.30.221

# Retrieve NODE TOKEN
sudo cat /var/lib/rancher/k3s/server/node-token

# Second & Third Master Node

curl -sfL https://get.k3s.io | INSTALL_K3S_EXEC='server --flannel-backend=none --disable=traefik --egress-selector-mode=disabled  --disable-network-policy --disable-kube-proxy --server https://172.16.30.221:6443 --token '<NODE_TOKEN_FROM_EXISTING_SERVER>' --tls-san 172.16.30.21' sh -s -
```
