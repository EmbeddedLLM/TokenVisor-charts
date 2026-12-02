#!/usr/bin/env bash
# Checks that platform installs the pinned Gateway API on an empty cluster and
# preserves shared components on a compatible cluster. It also checks that the
# values build uses the platform namespace and preserves Helm ownership.
set -euo pipefail

chart_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
test_dir=$(mktemp -d)
trap 'rm -rf -- "$test_dir"' EXIT
mkdir -p "$test_dir/bin" "$test_dir/chart/bin"
helper="$test_dir/chart/bin/tokenvisor-prereqs"
cp "$chart_dir/bin/tokenvisor-prereqs" "$helper"
cp "$chart_dir/values.single-node.yaml" "$test_dir/chart/"
export PATH="$test_dir/bin:$PATH"
export calls="$test_dir/calls" crds="$test_dir/crds"

cat > "$test_dir/bin/cluster-command" <<'STUB'
#!/usr/bin/env bash
command=${0##*/}
printf '%s %s\n' "$command" "$*" >> "$calls"
case "$command:$1 ${2:-}" in
  'kubectl:config current-context') printf 'test-cluster\n' ;;
  'kubectl:get crds') cat "$crds" ;;
  'kubectl:get namespace') printf '%s' "${namespace_ownership:-||}" ;;
  'kubectl:create namespace') printf 'kind: Namespace\n' ;;
  'kubectl:apply -f') if [[ $3 == - ]]; then cat >/dev/null; fi ;;
  'helm:list --namespace')
    [[ ${helm_list_fails:-0} == 0 ]] || exit 1
    printf '%s' "${tokenvisor_release:-}"
    ;;
  'helm:history tokenvisor') printf '%s\n' "${tokenvisor_history:?}" ;;
  'helm:get manifest')
    [[ ${helm_manifest_fails:-0} == 0 ]] || exit 1
    # The failed latest revision omits the Namespace.
    if [[ "$*" == *' --revision 5' ]]; then
      cat "${tokenvisor_manifest:?}"
    else
      printf '%s\n' 'apiVersion: v1' 'kind: ConfigMap' 'metadata: {name: failed-revision}'
    fi
    ;;
  'helm:status cnpg') [[ ${cnpg_installed:-0} == 1 ]] ;;
  'helm:status cert-manager') exit 1 ;;
esac
STUB
chmod +x "$test_dir/bin/cluster-command"
ln -s cluster-command "$test_dir/bin/kubectl"
ln -s cluster-command "$test_dir/bin/helm"

gateway_bundle() {
  local name
  for name in gatewayclasses gateways httproutes grpcroutes backendtlspolicies referencegrants tlsroutes; do
    printf '%s.gateway.networking.k8s.io %s %s v1 True\n' "$name" "$1" "$2"
  done > "$crds"
}

run_helper() {
  : > "$calls"
  "$helper" "$@" --apply --yes
}

reject_platform() {
  local expected=$1
  if run_helper platform > "$test_dir/result" 2>&1; then
    printf 'Unexpected success from platform\n' >&2
    exit 1
  fi
  grep -F "$expected" "$test_dir/result"
  if grep -E '^(kubectl (apply|create)|helm (install|upgrade))' "$calls"; then
    printf 'The helper changed the cluster before rejecting the preflight\n' >&2
    exit 1
  fi
}

studio="$test_dir/studio.yaml"
built="$test_dir/built.yaml"
printf 'studio:\n  config:\n    HOST: localhost:8080\n' > "$studio"

"$helper" values build --output "$built" "$studio"
yq -e '.llmd == null and .studio.config.HOST == "localhost:8080"' "$built" > /dev/null

: > "$crds"
export LLMD_NAMESPACE=dev-llm-d TOKENVISOR_NAMESPACE=dev-tokenvisor
run_helper platform
"$helper" values build --output "$built" "$studio"
yq -e '.llmd.createNamespace == false and .llmd.namespace == "dev-llm-d" and .emu.env.EMU_LLMD_NAMESPACE == "dev-llm-d"' "$built" > /dev/null
grep -F 'kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.6.3/standard-install.yaml' "$calls"
grep -E '^helm upgrade --install cnpg .*--version 0\.29\.2$' "$calls"

export cnpg_installed=1
for channel in standard experimental; do
  gateway_bundle v1.6.3 "$channel"
  printf 'tcproutes.gateway.networking.k8s.io v1.3.0 experimental v1alpha2 True\n' >> "$crds"
  run_helper platform
  if grep -E 'kubernetes-sigs/gateway-api/releases/|helm upgrade --install cnpg' "$calls"; then
    printf 'The helper reapplied a component already installed on the cluster\n' >&2
    exit 1
  fi
done

# A failed newer revision must not replace the deployed manifest as the source of truth.
export tokenvisor_release=tokenvisor tokenvisor_manifest="$test_dir/tokenvisor-manifest.yaml"
export tokenvisor_history='[{"revision":5,"status":"deployed"},{"revision":6,"status":"failed"}]'
cat > "$tokenvisor_manifest" <<'YAML'
apiVersion: v1
kind: Namespace
metadata:
  name: dev-llm-d
YAML
namespace_ownership='tokenvisor|dev-tokenvisor|Helm' run_helper platform
"$helper" values build --mode single-node --output "$built" "$studio"
yq -e '.llmd.createNamespace == true and .deployment.mode == "single-node" and .studio.config.HOST == "localhost:8080"' "$built" > /dev/null

for incomplete_ownership in 'tokenvisor|dev-tokenvisor|' 'tokenvisor||Helm'; do
  namespace_ownership="$incomplete_ownership" reject_platform \
    'namespace dev-llm-d is in the deployed tokenvisor manifest but its live Helm ownership does not match'
done

helm_manifest_fails=1 reject_platform 'could not read the deployed tokenvisor manifest for revision 5'
tokenvisor_history='[{"revision":6,"status":"failed"}]' reject_platform \
  'expected one deployed revision of the tokenvisor Helm release in dev-tokenvisor'

# A release can use llm-d without managing its Namespace.
cat > "$tokenvisor_manifest" <<'YAML'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: llm-d-epp
  namespace: dev-llm-d
YAML
for foreign_ownership in '||' 'llm-d|dev-tokenvisor|Helm' 'tokenvisor|another-namespace|Helm'; do
  namespace_ownership="$foreign_ownership" run_helper platform
  "$helper" values build --output "$built" "$studio"
  yq -e '.llmd.createNamespace == false' "$built" > /dev/null
done
namespace_ownership='tokenvisor|dev-tokenvisor|Helm' reject_platform \
  'namespace dev-llm-d claims tokenvisor Helm ownership but is absent from the deployed manifest'
unset tokenvisor_release
helm_list_fails=1 reject_platform 'could not check for the tokenvisor Helm release in dev-tokenvisor'

gateway_bundle v1.2.0 experimental
reject_platform 'requires a Gateway API 1.x bundle of at least v1.6.1'
gateway_bundle v1.6.3 experimental
sed '/^backendtlspolicies\./d' "$crds" > "$test_dir/partial-crds"
mv "$test_dir/partial-crds" "$crds"
reject_platform 'backendtlspolicies.gateway.networking.k8s.io must exist'
gateway_bundle v1.6.3 experimental
sed '/^tlsroutes\./s/experimental/standard/' "$crds" > "$test_dir/mixed-crds"
mv "$test_dir/mixed-crds" "$crds"
reject_platform 'expected v1.6.3 experimental. Update the Gateway API CRDs to one supported bundle before rerunning platform --apply.'

: > "$crds"
run_helper gpu amd
grep -E '^helm install cert-manager .*--version v1\.21\.3 ' "$calls"
printf '%s.cert-manager.io v1 True\n' certificates certificaterequests issuers > "$crds"
run_helper gpu amd
grep -F 'helm upgrade --install amd-gpu-operator' "$calls"
if grep -E '^helm (install|upgrade).*cert-manager' "$calls"; then
  printf 'The AMD helper changed the existing cert-manager installation\n' >&2
  exit 1
fi

# The Intel helper must use the same cert-manager baseline as the AMD helper.
: > "$crds"
run_helper gpu intel
grep -E '^helm install cert-manager .*--version v1\.21\.3 ' "$calls"
printf '%s.cert-manager.io v1 True\n' certificates certificaterequests issuers > "$crds"
run_helper gpu intel
grep -F 'helm upgrade --install dp-operator' "$calls"
if grep -E '^helm (install|upgrade).*cert-manager' "$calls"; then
  printf 'The Intel helper changed the existing cert-manager installation\n' >&2
  exit 1
fi

printf 'TokenVisor platform prerequisite checks passed\n'
