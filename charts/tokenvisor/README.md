# TokenVisor Helm Chart

This chart deploys TokenVisor and the default data/observability stack.

The chart does **not** install Kubernetes distro components, CNI, or storage providers. Use the prerequisite helper for the standard install path, and use the referenced docs when your cluster needs customization.

```bash
cd charts/tokenvisor
./bin/tokenvisor-prereqs --help
```

## Upgrade notes

### Email sender configuration

The chart no longer sets a default value for `emu.config.EMU_FROM_EMAIL`. If you omit both sender settings, EMU still uses `no-reply@tokenvisor.ai`.

Rename `emu.config.EMU_FROM_EMAIL` to `emu.config.EMU_EMAIL_FROM` in your own values file, preserving your sender address. `EMU_FROM_EMAIL` is deprecated and will be removed in a future release; it remains supported for now. If both names are set, `EMU_EMAIL_FROM` takes precedence.

### Browser authentication

EMU now owns Studio sign-in. Before you upgrade, do these steps:

- **Auth0 callback URL.** The callback URL is now `https://<public origin>/api/v1/auth/browser/auth0/callback`. Earlier releases used `https://<public origin>/auth/callback/auth0`. Add the new URL to the Auth0 **Allowed Callback URLs** before you upgrade; Auth0 sign-in fails until you do. The existing `/api/v1` route sends the callback to EMU. After you test sign-in, remove the old URL.
- **Portal link.** `studio.config.EMBEDDED_LOGOUT_URL` is removed. Set `emu.config.EMU_BROWSER_LOGOUT_REDIRECT_URL` to the same value. The chart gives this value to Studio for the portal link, and EMU uses it after federated logout. Register it in the Auth0 **Allowed Logout URLs**.
- **Client addresses.** Set `emu.config.EMU_FORWARDED_ALLOW_IPS` to the gateway source IPs or dedicated CIDRs seen by EMU. Include upstream HTTP proxies only when their addresses remain in `X-Forwarded-For`. A layer 4 load balancer that preserves the client IP needs no entry. See [proxy examples and verification](https://docs.tokenvisor.ai/Guide-for-Platform-Admins/authentication-and-access/studio-authentication.html#trusted-proxies-and-client-addresses).
- **Public URL and cookies.** The chart derives `EMU_BROWSER_PUBLIC_URL` and `EMU_BROWSER_SECURE_COOKIES` from `studio.config.ORIGIN`. `studio.config.USE_SECURE_COOKIES` has no effect; you can remove it.

Users must sign in again after the upgrade. See [Studio authentication](https://docs.tokenvisor.ai/Guide-for-Platform-Admins/authentication-and-access/studio-authentication.html) for all settings.

## What Gets Installed

Enabled by default:

- EMU API, Starling worker + beat, Studio UI
- ClickHouse (CRs), CNPG/Postgres (CRs), Dragonfly (CR)
- VictoriaMetrics (CRs), VictoriaLogs (subchart)

Optional:

- Grafana (CRs + datasources)
- VMAlert (alerts/rules)
- Fluent Bit (log shipping)

## Recommended Install Flow

Run from the chart root:

```bash
cd charts/tokenvisor
ls README.md Chart.yaml values.yaml
```

### 1. Bootstrap Kubernetes/CNI

The installation uses Kubernetes 1.36, Gateway API v1.6.3 Standard, Helm v3.22.1 and a kubectl 1.36 client. On each Linux Kubernetes node, run `stat -fc %T /sys/fs/cgroup` and confirm it reports `cgroup2fs`.

Choose one cluster guide:

- [RKE2 v1.36.6+rke2r1](docs/RKE2.md), with bundled Cilium 1.20.4.
- [k3d development cluster](docs/K3D.md), with K3s v1.36.6+k3s1 and Cilium 1.20.5.

For production hosts, also review [host setup](docs/HOST_SETUP.md), especially when using OpenEBS or enabling `fluentbit.enabled=true`.

#### Node labels (control-plane nodes)

In `deployment.mode=ha` the platform components (emu, studio, starling, ClickHouse, VictoriaMetrics, etc.) are pinned one-per-node via a `node-role.kubernetes.io/control-plane: "true"` nodeSelector and tolerate the matching `NoSchedule` taint. `deployment.mode=ha` requires at least `global.minNodesRequired` (default 3) such nodes.

RKE2 server nodes already carry this label with value `"true"`, so no action is needed there. On distributions that don't set it (for example kubeadm sets the label with an empty value), add the explicit `"true"` value the chart matches on:

```bash
kubectl label node <CONTROL_PLANE_NODE> node-role.kubernetes.io/control-plane=true --overwrite
```

Per-service overrides (`<svc>.nodeSelector` / `.tolerations` / `.affinity`) are available if you want a different placement.

### 2. Check Cilium

After cluster bootstrap, verify Cilium:

```bash
kubectl -n kube-system get pods | grep cilium
```

### 3. Run Platform Prerequisites

The helper checks the Gateway API CRDs and creates `GatewayClass/cilium` when needed. See [helper options](docs/PREREQS_HELPER.md).

```bash
# Required platform CRDs/operators.
./bin/tokenvisor-prereqs platform --apply

# If enabling grafana.enabled or fluentbit.enabled, use this instead.
# Apply docs/HOST_SETUP.md first when enabling fluentbit.enabled on production/RKE2 nodes.
./bin/tokenvisor-prereqs platform --include-grafana --include-fluent --apply

# Optional GPU path, when SkyPilot or llm-d will run GPU workloads.
./bin/tokenvisor-prereqs gpu nvidia --apply
# and/or:
./bin/tokenvisor-prereqs gpu amd --apply
# and/or:
./bin/tokenvisor-prereqs gpu intel --apply
```

For Intel, prepare the host `xe` driver first and review [GPU setup](docs/GPU.md#intel-path-device-plugin-operator-and-xpumd). The Intel helper installs the device plugins and XPUMD.

Check that the `ACCEPTED` column shows `True` for the Cilium GatewayClass.

```bash
kubectl get gatewayclass cilium
```

If you use RKE2 and the class stays unaccepted, see [Recover Gateway startup](docs/RKE2.md#recover-gateway-startup).

### 4. Create Application Secrets

```bash
./bin/tokenvisor-prereqs secrets init --interactive
# Review .local/tokenvisor-secrets.yaml if needed.
./bin/tokenvisor-prereqs secrets apply
```

### 5. Configure Storage

Use Kubernetes quantities with an explicit unit for every storage size, such as `5Gi`, `100Gi`, or `1Ti`. A bare value such as `30` means 30 bytes, not 30 GiB.

```bash
# Only when audit media storage is wanted: choose external S3 or bundled SeaweedFS.
./bin/tokenvisor-prereqs storage audit-s3 --apply

# If audit S3 is external but SeaweedFS should provide RWX model storage.
# No need to rerun this if bundled SeaweedFS is selected in `audit-s3`
./bin/tokenvisor-prereqs storage seaweedfs --apply

# Optional after SeaweedFS installation path: create RWX model claims.
./bin/tokenvisor-prereqs storage model-pvcs --apply
```

Skip `storage audit-s3` and keep audit mode `off` when audit media storage is not wanted. See [External S3](docs/SEAWEEDFS.md#external-s3) for a bucket creation example and required permissions. See [Bundled SeaweedFS](docs/SEAWEEDFS.md#bundled-seaweedfs) for topology, durability, existing deployments, and hostPath/PVC choices. For other model-storage backends, see `docs/STORAGE.md`.

### 6. Finish Prerequisites

```bash
# Private GHCR pull secrets.
export GHCR_USERNAME='<github-username>'
export GHCR_TOKEN='<github-pat-with-read-packages>'
./bin/tokenvisor-prereqs secrets ghcr --apply

# SkyPilot API server.
# Default storage class is openebs-three-replica.
./bin/tokenvisor-prereqs skypilot --sc '<your-storage-class>' --apply
# If the default storage class is correct:
# ./bin/tokenvisor-prereqs skypilot --apply
```

### 7. Customize TokenVisor Values

At minimum, set Studio public URL values. `HOST` is host or `host:port` with no scheme. `ORIGIN` includes scheme. The chart derives EMU's browser-session URL from `ORIGIN`, and enables secure cookies when `ORIGIN` starts with `https://`.

Create the Studio values file:

```bash
cat > .local/studio-values.yaml <<'YAML'
studio:
  config:
    HOST: "studio.example.com"
    ORIGIN: "https://studio.example.com"
YAML
```

Install [Mike Farah `yq` v4](https://github.com/mikefarah/yq#install) and run the command for your deployment mode. The build includes the settings generated by `platform --apply`.

**HA (default)**

```bash
./bin/tokenvisor-prereqs values build \
  .local/studio-values.yaml
```

**Single-node**

```bash
./bin/tokenvisor-prereqs values build \
  --mode single-node \
  .local/studio-values.yaml
```

**With audit storage**

```bash
./bin/tokenvisor-prereqs values build \
  .local/audit-s3-values.yaml \
  .local/studio-values.yaml
```

For a single-node deployment with audit storage, add `--mode single-node` before the two file paths.

The build writes `.local/deployed-values.yaml`. To update it, edit your source values and run the same command again.

### 8. Install TokenVisor

Download the chart dependency and run the final readiness check:

```bash
helm dependency update .

# HA/default:
./bin/tokenvisor-prereqs check

# Single-node, instead of the preceding check command:
# TOKENVISOR_MODE=single-node ./bin/tokenvisor-prereqs check
```

`helm dependency update .` downloads chart dependencies into the local ignored `charts/` directory. This repo does not commit generated dependency archives or `Chart.lock`.

The check requires the final values file to exist. When it succeeds, it prints this install/upgrade command:

```bash
helm upgrade --install tokenvisor . \
  --namespace tokenvisor \
  --create-namespace \
  -f .local/deployed-values.yaml
```

For direct HTTP NodePort access, set `HOST` and an `http://` `ORIGIN` to the reachable address in `.local/studio-values.yaml` before building the final values. The chart then disables secure cookies. If the address is known only after the first install, update that source file, repeat `values build`, and run the same Helm upgrade command. See [Studio Public URL](docs/CUSTOMIZATION.md#studio-public-url-required).

## Post-Install Checks

Initial startup of ClickHouse, CNPG, VictoriaMetrics, EMU, Starling, and Studio can take time.

```bash
kubectl -n tokenvisor get pods
kubectl -n tokenvisor get gateway cilium-gateway
kubectl -n tokenvisor describe gateway cilium-gateway
kubectl -n tokenvisor get httproute
```

For debugging, see `docs/TROUBLESHOOTING.md`.

For broader customization, see:

- `docs/CUSTOMIZATION.md`
- `docs/SINGLE_NODE.md`
- `docs/STORAGE.md`
- `docs/GPU.md`
- `docs/SKYPILOT.md`
- `docs/LLMD.md`
- `docs/NETWORK.md`

## Reference Docs

- `docs/PREREQS_HELPER.md`
- `docs/RKE2.md`
- `docs/K3D.md`
- `docs/HOST_SETUP.md`
- `docs/STORAGE.md`
- `docs/SEAWEEDFS.md`
- `docs/SECRETS.md`
- `docs/OPERATORS.md`
- `docs/GPU.md`
- `docs/SKYPILOT.md`
- `docs/CUSTOMIZATION.md`
- `docs/SINGLE_NODE.md`
- `docs/NETWORK.md`
- `docs/TROUBLESHOOTING.md`
