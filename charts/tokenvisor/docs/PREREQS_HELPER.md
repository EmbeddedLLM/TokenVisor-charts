# Prerequisite Helper

`bin/tokenvisor-prereqs` is the recommended way to bootstrap the standard TokenVisor chart prerequisites. Use the manual docs when you need customization, when your cluster already has equivalent infrastructure, or for prerequisite areas the helper intentionally leaves as operator decisions.

The helper covers:

- platform CRDs/operators required by the chart
- optional Grafana and Fluent operators
- conditional NVIDIA/AMD GPU operators and Intel device plugins + XPUMD for SkyPilot or llm-d workloads
- local app secrets and GHCR pull secrets
- upstream SkyPilot API server
- local-path installation for RKE2/dev clusters
- external audit S3 configuration or helper-managed bundled SeaweedFS S3 + CSI
- independent SeaweedFS + CSI installation for RWX model storage
- SeaweedFS Filer HTTP JWT authentication and read-only consumer key handoff
- optional, separately drained SeaweedFS CSI authentication update
- SeaweedFS CSI model PV/PVC manifests as a separate optional step
- deterministic local Helm values assembly
- readiness checks before installing TokenVisor

The helper intentionally does not install Kubernetes/CNI or OpenEBS.

Run commands from the chart root:

```bash
cd charts/tokenvisor
./bin/tokenvisor-prereqs --help
```

Commands that change the cluster require `--apply`. When `--apply` is omitted, the helper only reviews what it would do or renders the local manifest/value file. Use `--yes` to skip the final apply confirmation; interactive setup commands such as `storage audit-s3` and `storage seaweedfs` still require a terminal for their configuration prompts.

## Failure and rerun behavior

The helper is forward-only. If a step fails, earlier successful steps remain in the cluster. Fix the cause and rerun the same command.

Most commands are safe to rerun on an already bootstrapped or partially bootstrapped cluster. They skip known existing resources where needed, and most apply/install actions use `kubectl apply` or `helm upgrade --install`.

SeaweedFS topology is the exception. If `.local/seaweedfs-values.yaml` already exists, the helper defaults to preserving it instead of rebuilding topology from fresh defaults. Edit and apply that file manually for an existing installation. The helper is not a rollback or drift-management tool; immutable Kubernetes fields, changed Helm values, and manually modified installs require operator review.

## Recommended bootstrap flow

Use this sequence from the chart root after the Kubernetes cluster and CNI are ready:

```bash
cd charts/tokenvisor

# Platform CRDs/operators.
./bin/tokenvisor-prereqs platform --apply
# If enabling grafana.enabled or fluentbit.enabled, use this apply command instead.
# Apply docs/HOST_SETUP.md first when enabling fluentbit.enabled on production/RKE2 nodes.
./bin/tokenvisor-prereqs platform --include-grafana --include-fluent --apply

# Optional GPU path, when SkyPilot or llm-d will run GPU workloads.
./bin/tokenvisor-prereqs gpu nvidia --apply
# or:
./bin/tokenvisor-prereqs gpu amd --apply
# or:
./bin/tokenvisor-prereqs gpu intel --apply

# App secrets.
./bin/tokenvisor-prereqs secrets init --interactive
# view/edit the secrets in .local/tokenvisor-secrets.yaml
./bin/tokenvisor-prereqs secrets apply

# Required when enabling inference audit storage: choose external S3 or bundled SeaweedFS.
./bin/tokenvisor-prereqs storage audit-s3 --apply

# If audit S3 is external but SeaweedFS should provide RWX model storage.
./bin/tokenvisor-prereqs storage seaweedfs --apply

# Optional after either SeaweedFS installation path: create static RWX model claims.
./bin/tokenvisor-prereqs storage model-pvcs --apply

# Private GHCR pull secrets.
export GHCR_USERNAME='<github-username>'
export GHCR_TOKEN='<github-pat-with-read-packages>'
./bin/tokenvisor-prereqs secrets ghcr --apply

# SkyPilot API server.
./bin/tokenvisor-prereqs skypilot --apply

# After creating .local/studio-values.yaml as shown in README.md:
./bin/tokenvisor-prereqs values build \
  .local/studio-values.yaml
# For audit storage, pass .local/audit-s3-values.yaml before the Studio file.
# For single-node, add: --mode single-node

helm dependency update .
./bin/tokenvisor-prereqs check
```

`helm dependency update .` downloads chart dependencies into the local ignored `charts/` directory.

When `check` passes, install the TokenVisor Helm release using the README install command and your local values files.

## Platform bootstrap

```bash
./bin/tokenvisor-prereqs platform --apply
```

Include optional operators:

```bash
./bin/tokenvisor-prereqs platform --include-grafana --apply
./bin/tokenvisor-prereqs platform --include-fluent --apply
```

Before using `--include-fluent` on production/RKE2 nodes, apply the host inotify sysctl settings from `docs/HOST_SETUP.md` on every node.

For non-interactive use:

```bash
./bin/tokenvisor-prereqs platform --apply --yes
```

The platform phase:

- creates the `tokenvisor`, `skypilot` and `llm-d` namespaces
- uses compatible Gateway API CRDs already installed, or installs the v1.6.3 Standard bundle when the Gateway API CRDs are absent
- creates `GatewayClass/cilium` only if Cilium pods are detected and the class is missing
- applies `ServiceMonitor` and `PodMonitor` CRDs
- installs the required VictoriaMetrics, Dragonfly, ClickHouse, and CNPG operators. The CNPG chart pin is `0.29.2`
- patches the Dragonfly operator metrics binding to `0.0.0.0:8080`
- optionally installs the Grafana Operator when `--include-grafana` is passed
- optionally installs the Fluent Operator when `--include-fluent` is passed

The helper writes operator values and `.local/platform-values.yaml`.

On upgrades it uses the deployed `tokenvisor` manifest to keep any Helm-managed llm-d namespace in the chart. The helper stops if it cannot read the deployed revision or the live ownership disagrees.

Install [Mike Farah `yq` v4](#build-tokenvisor-values) before running `platform --apply` on an existing release.

`values build` includes the generated platform values automatically.

## Storage

This helper does not install OpenEBS. OpenEBS/Mayastor requires host preparation, node labels, disk choices, and DiskPool manifests. Follow the storage docs for that path.

For RKE2/dev clusters that need `local-path`:

```bash
./bin/tokenvisor-prereqs storage local-path --apply
```

This skips if `StorageClass/local-path` already exists. Otherwise, it installs Rancher local-path-provisioner `v0.0.34`. It does not mark `local-path` as the default StorageClass.

Configure audit S3 storage with:

```bash
./bin/tokenvisor-prereqs storage audit-s3 --apply
```

The interactive command starts by asking whether S3 storage is external. The external path renders an EMU values override and patches the two audit S3 keys into the existing `emu-secret`; it does not install SeaweedFS. The bundled path separately prompts for the volume-server count, number of data copies, data directories per server, and `hostPath` or PVC backing. PVC-backed volume data has its own StorageClass and per-directory size. It then installs SeaweedFS with its authenticated filer S3 gateway, creates the audit bucket, and installs the SeaweedFS CSI driver.

Fresh bundled and standalone SeaweedFS installs enable both Filer HTTP JWT directions and configure CSI with the same release-owned `security.toml` from the start. The helper generates distinct high-entropy signing keys and keeps them in the release's `*-security-config` ConfigMap; it never prints keys or writes them to committed values. Consumers such as Oyster receive only a namespace-local Secret containing the read key. The write key remains owned by TokenVisor and is used by CSI for its optional authenticated copy operation.

For an existing helper-managed SeaweedFS release, migrate Filer authentication without touching CSI:

```bash
./bin/tokenvisor-prereqs storage seaweedfs-auth --apply
```

This operation is intentionally SeaweedFS-only. It preserves existing keys, generates only missing keys, waits for the SeaweedFS Helm rollout, and checks that both signing-key sections remain present. Existing CSI PVCs remain functional through Filer gRPC; until CSI is upgraded, its Filer HTTP copy optimization receives a 401 and falls back to ordinary chunk copying.

Give a consumer only the read key by creating a namespace-local Secret:

```bash
./bin/tokenvisor-prereqs storage seaweedfs-read-secret \
  --namespace oyster \
  --secret seaweedfs-filer-read \
  --apply
```

The command reads the key from the TokenVisor-owned security ConfigMap and does not grant the consumer access to that ConfigMap or reveal the write key. Keep the Secret in the deployment secret-management system rather than committing it to Git.

When the optimization is worth a separate maintenance window, update CSI with:

```bash
./bin/tokenvisor-prereqs storage seaweedfs-csi-auth --apply
```

The helper updates the CSI Helm release and reports the controller, node, and mount rollout state plus PVC consumers by node. Because the node and mount DaemonSets use `OnDelete`, existing pods are not restarted by Helm. Follow the per-node cordon/evict/delete/verify procedure in [SEAWEEDFS.md](SEAWEEDFS.md); the helper does not evict application workloads automatically. A single-replica controller may also be held Pending by required anti-affinity until its old pod is removed.

Audit storage configuration does not change capture policy. Capture defaults to `opt_out`; set `EMU_AUDIT_RECORD_MODE` explicitly in the TokenVisor values when a different policy is required.

It does not adopt or overwrite manually installed SeaweedFS/CSI Helm releases. It also does not create the RWX model claims automatically: model storage remains an explicit choice.

When audit S3 is external but SeaweedFS should provide RWX model storage, install SeaweedFS and its CSI driver without enabling S3:

```bash
./bin/tokenvisor-prereqs storage seaweedfs --apply
```

Do not run `storage seaweedfs` after selecting bundled audit S3. The bundled path already installs the same SeaweedFS release with its S3 gateway enabled, and the helper rejects the standalone command to avoid disabling that gateway accidentally.

For the generated local files, hostPath preparation, and existing-deployment migration, see `docs/SEAWEEDFS.md`. Build the final TokenVisor Helm values file as shown in `README.md`.

After SeaweedFS CSI is installed, create the static model PV/PVC manifests:

```bash
./bin/tokenvisor-prereqs storage model-pvcs --apply
```

Defaults:

- shared SeaweedFS path: `/shared_hf_repo`
- Kubernetes PV/PVC binding size: `20Gi`

Customize them only if needed:

```bash
./bin/tokenvisor-prereqs storage model-pvcs \
  --path /custom_hf_repo \
  --size 100Gi \
  --apply
```

The generated manifest is written to `.local/seaweedfs-model-storage.yaml`. For SeaweedFS CSI static PVs, `--size` is Kubernetes PV/PVC binding metadata; it is not a hard SeaweedFS quota. The PVs do not override replication, so new writes inherit the SeaweedFS filer or master default.

Check storage readiness:

```bash
./bin/tokenvisor-prereqs storage check
```

## Build TokenVisor Values

The values build requires [Mike Farah `yq` v4](https://github.com/mikefarah/yq#install). For example, install the pinned Linux AMD64 binary without root access:

```bash
mkdir -p "${HOME}/.local/bin"
wget \
  https://github.com/mikefarah/yq/releases/download/v4.53.3/yq_linux_amd64 \
  -O "${HOME}/.local/bin/yq"
chmod +x "${HOME}/.local/bin/yq"
export PATH="${HOME}/.local/bin:${PATH}"
yq --version
```

Use the official installation instructions for other operating systems and architectures. Add `${HOME}/.local/bin` to your shell profile if it is not already in `PATH`.

Choose the [values build command for your deployment mode](../README.md#7-customize-tokenvisor-values).

The command merges files in this order. Later files take precedence.

1. `.local/platform-values.yaml`, when present.
2. `values.single-node.yaml`, when you select `--mode single-node`.
3. The values files you pass, in argument order.

Keep a separate set of local values for each cluster.

The command writes `.local/deployed-values.yaml` by default. To write to another path, use `--output PATH`, then run `check --values PATH` with that same path.

## GPU operators

GPU setup is conditional. Use this when SkyPilot or llm-d will run GPU workloads.

Check whether GPU operator/runtime pods already exist:

```bash
./bin/tokenvisor-prereqs gpu check
```

Install the NVIDIA GPU Operator path:

```bash
./bin/tokenvisor-prereqs gpu nvidia --apply
```

The NVIDIA command checks for NVIDIA GPU Operator/runtime pods across all namespaces first. If pods such as `gpu-operator`, `nvidia-gpu-operator`, `gpu-feature-discovery`, `nvidia-device-plugin-daemonset`, `nvidia-container-toolkit-daemonset`, or `nvidia-dcgm-exporter` already exist, it prints them and skips installation.

By default, the helper installs the NVIDIA chart as Helm release `gpu-operator` in namespace `gpu-operator` with:

- `driver.enabled=false`
- `toolkit.enabled=false`
- `migManager.enabled=false`

Override the namespace if needed:

```bash
./bin/tokenvisor-prereqs gpu nvidia --namespace nvidia-gpu-operator --apply
```

Install the AMD GPU Operator path:

```bash
./bin/tokenvisor-prereqs gpu amd --apply
```

The AMD command installs cert-manager, writes `.local/amd-metrics-exporter-config.yaml`, applies it, and installs the ROCm GPU Operator chart in namespace `amd-gpu-operator`.

Install the Intel Device Plugin Operator, GPU plugin, and XPUMD:

```bash
./bin/tokenvisor-prereqs gpu intel --apply
```

Host Intel GPU drivers must already be installed. The helper reuses an installed cert-manager, or installs cert-manager `v1.21.3` when cert-manager is absent. It installs NFD `0.19.0` if the standard Helm release is missing, and it does not change an existing release. It installs or upgrades `dp-operator` and `gpu-plugin` `0.37.0` in `inteldeviceplugins-system`, enabling Intel NodeFeatureRules, monitoring access, and one workload slot per GPU (`sharedDevNum=1`). It also installs or upgrades the official XPUMD chart `2.2.0`, release `intel-xpumd`, in namespace `intel-xpumd`, using `files/intel/intel-xpumd-values.yaml`.

Customize plugin/exporter namespaces or pass additional XPUMD values:

```bash
./bin/tokenvisor-prereqs gpu intel \
  --namespace inteldeviceplugins-system \
  --monitoring-namespace intel-xpumd \
  --values .local/xpumd-overrides.yaml \
  --apply
```

`INTEL_GPU_NAMESPACE` overrides the default plugin namespace. `--values` applies only to XPUMD. Intel releases preserve installed values with `--reuse-values`, while explicit settings and supplied files override them.

TokenVisor's VictoriaMetrics configuration automatically discovers XPUMD pods across all namespaces, like the AMD and NVIDIA exporters. No separate Intel scrape override is needed. Follow [GPU.md](GPU.md#intel-path-device-plugin-operator-and-xpumd) for supported hardware, SkyPilot compatibility, metrics configuration, and verification. `gpu check` detects Intel plugin pods; it does not validate node resources, product labels, or exporter readiness.

After any vendor path, follow `docs/GPU.md` for node/runtime notes.

## Check readiness

```bash
./bin/tokenvisor-prereqs check
```

For single-node installs:

```bash
TOKENVISOR_MODE=single-node ./bin/tokenvisor-prereqs check
```

The check validates the final deployment values file, local tools, namespaces, Gateway API, required operator CRDs, model PVC, required secrets and keys, the TokenVisor GHCR pull secret, SkyPilot service, and the VictoriaLogs chart dependency. If audit S3 is configured, it also validates the audit credential keys and bundled SeaweedFS infrastructure. Otherwise it warns to keep audit capture off. It intentionally does not make an S3 object request. It also reports optional prerequisites such as `local-path`, SeaweedFS CSI, Grafana, Fluent Bit, and GPU operator/runtime pods without failing when they are absent. When all checks pass, it prints the complete Helm install/upgrade command. Use `check --values PATH` when the final values file has a custom name or location.

## SkyPilot

```bash
./bin/tokenvisor-prereqs skypilot --apply
```

Defaults:

- Helm release: `skypilot`
- namespace: `skypilot`
- chart version: `0.12.0`
- image: `ghcr.io/embeddedllm/skypilot:v0.12.0-ellm.20261118.4`
- storage class: `openebs-three-replica`

Customize common settings:

```bash
./bin/tokenvisor-prereqs skypilot \
  --sc '<your-storage-class>' \
  --image '<your-skypilot-image>' \
  --apply
```

The generated upstream chart values are written to `.local/skypilot-values.yaml`. Use `docs/SKYPILOT.md` for deeper customization.

## Create namespaces

```bash
./bin/tokenvisor-prereqs create-namespaces --apply
```

## Prepare secrets

Create a local editable secrets file from the template:

```bash
./bin/tokenvisor-prereqs secrets init
```

Or use the interactive generator. It creates secure defaults for required internal secrets, Grafana admin password, and `EMU_DB_PATH`. Internal secret/password prompts are hidden following standard password-entry practice. Provider API key prompts are visible for paste verification; press Enter to leave them empty.

```bash
./bin/tokenvisor-prereqs secrets init --interactive
```

Edit .local/tokenvisor-secrets.yaml

Apply after replacing all `CHANGE_ME_` values:

```bash
./bin/tokenvisor-prereqs secrets apply
```

The helper refuses to apply the file while `CHANGE_ME_` placeholders remain. It creates namespaces referenced by the manifest before applying the secrets.

## Create GHCR pull secrets

```bash
export GHCR_USERNAME='<github-username>'
export GHCR_TOKEN='<github-pat-with-read-packages>'
./bin/tokenvisor-prereqs secrets ghcr --apply
```

This creates or updates `registry-secret` in the `tokenvisor` namespace.

## Namespace overrides

Defaults are `tokenvisor` and `skypilot`. Override if needed:

```bash
TOKENVISOR_NAMESPACE=tokenvisor-prod \
SKYPILOT_NAMESPACE=skypilot-prod \
./bin/tokenvisor-prereqs check
```

If you use non-default namespaces, keep chart values and external service endpoints consistent.
