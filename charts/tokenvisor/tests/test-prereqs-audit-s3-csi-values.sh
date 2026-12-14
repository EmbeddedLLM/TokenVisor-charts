#!/usr/bin/env bash
# Checks audit S3 apply reconciles saved CSI values with current chart defaults.
set -euo pipefail

chart_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
test_dir=$(mktemp -d)
trap 'rm -rf -- "$test_dir"' EXIT
mkdir -p "$test_dir/bin" "$test_dir/chart/bin" "$test_dir/chart/.local"
helper="$test_dir/chart/bin/tokenvisor-prereqs"
cp "$chart_dir/bin/tokenvisor-prereqs" "$helper"
export PATH="$test_dir/bin:$PATH"
export calls="$test_dir/calls"
unset SEAWEEDFS_CHART_VERSION SEAWEEDFS_CSI_CHART_VERSION SEAWEEDFS_NAMESPACE SEAWEEDFS_RELEASE SEAWEEDFS_SECURITY_CONFIG
security_toml="$test_dir/security.toml"
export security_base64
cat > "$security_toml" <<'TOML'
[jwt.filer_signing]
key = "fedcba9876543210fedcba9876543210"
[jwt.filer_signing.read]
key = "0123456789abcdef0123456789abcdef"
TOML
security_base64=$(base64 < "$security_toml" | tr -d '\n')

cat > "$test_dir/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
printf 'kubectl %s\n' "$*" >> "$calls"
joined=" $* "
case "$joined" in
  *" get secret emu-secret "*|*" get storageclass "*) exit 0 ;;
  *" get secret seaweedfs-security-config "*)
    printf '%s' "$security_base64"
    ;;
  *" create namespace "*) printf 'apiVersion: v1\nkind: Namespace\n' ;;
  *" create secret generic seaweedfs-security-config "*) printf 'apiVersion: v1\nkind: Secret\n' ;;
  *" apply -f - "*) cat >/dev/null ;;
  *) : ;;
esac
STUB

cat > "$test_dir/bin/helm" <<'STUB'
#!/usr/bin/env bash
printf 'helm %s\n' "$*" >> "$calls"
case "$1 $2" in
  'status seaweedfs'|'status seaweedfs-csi-driver') exit 1 ;;
  *) : ;;
esac
STUB
chmod +x "$test_dir/bin/kubectl" "$test_dir/bin/helm"

local_dir="$test_dir/chart/.local"
cat > "$local_dir/seaweedfs-values.yaml" <<'YAML'
master:
  data:
    storageClass: local-path
volume:
  replicas: 1
  dataDirs:
    - type: persistentVolumeClaim
      storageClass: legacy-volume-class
      size: 10Gi
YAML
cat > "$local_dir/seaweedfs-s3-config-secret.yaml" <<'YAML'
apiVersion: v1
kind: Secret
metadata:
  name: seaweedfs-s3-config
YAML
cat > "$local_dir/audit-s3-values.yaml" <<'YAML'
emu:
  config:
    EMU_AUDIT_S3_ENDPOINT_URL: "http://seaweedfs-s3.seaweedfs.svc.cluster.local:8333"
    EMU_AUDIT_S3_BUCKET: "tokenvisor-audit"
    EMU_AUDIT_S3_REGION: "us-east-1"
    EMU_AUDIT_S3_KEY_PREFIX: "audit-media"
YAML
cat > "$local_dir/audit-s3-secret.yaml" <<'YAML'
data:
  EMU_AUDIT_S3_ACCESS_KEY: YXVkaXQtYWNjZXNz
  EMU_AUDIT_S3_SECRET_KEY: YXVkaXQtc2VjcmV0
YAML

write_old_csi_values() {
  cat > "$local_dir/seaweedfs-csi-values.yaml" <<'YAML'
seaweedfsFiler: "seaweedfs-filer.seaweedfs:8888"
storageClassName: retained-storage-class
security:
  enabled: true
  existingConfigMap: seaweedfs-security-config
node:
  updateStrategy:
    type: OnDelete
mountService:
  updateStrategy:
    type: OnDelete
YAML
}

assert_applied_csi_values() {
  local expected_journal="$1"
  : > "$calls"
  "$helper" storage audit-s3 --apply --yes >/dev/null
  yq eval -e '.storageClassName == "retained-storage-class" and .security.existingConfigMap == "seaweedfs-security-config"' \
    "$local_dir/seaweedfs-csi-values.yaml" >/dev/null
  grep -F -- "-f $local_dir/seaweedfs-csi-values.yaml" "$calls" >/dev/null
  grep -F -- '--set security.enabled=true' "$calls" >/dev/null
  grep -E -- '--set-string security.existingConfigMap=( |$)' "$calls" >/dev/null
  grep -F -- '--set-string security.existingSecret=seaweedfs-security-config' "$calls" >/dev/null
  grep -F -- '--version 4.57.0' "$calls" >/dev/null
  grep -F -- '--version 0.2.49' "$calls" >/dev/null
  if [ -n "$expected_journal" ]; then
    grep -F -- "--set-string node.mountStateDir=$expected_journal" "$calls" >/dev/null
  elif grep -F -- 'node.mountStateDir=' "$calls"; then
    printf 'The helper replaced an explicit mount journal path\n' >&2
    exit 1
  fi
}

# Old rendered audit values keep their storage-class override and gain the journal default.
write_old_csi_values
yq eval -e '.node.mountStateDir == null' "$local_dir/seaweedfs-csi-values.yaml" >/dev/null
assert_applied_csi_values /csi/mount-state

# Re-running with an operator-set journal path preserves that explicit path.
write_old_csi_values
yq -i '.node.mountStateDir = "/var/lib/seaweedfs/mount-state"' "$local_dir/seaweedfs-csi-values.yaml"
assert_applied_csi_values ""
yq eval -e '.node.mountStateDir == "/var/lib/seaweedfs/mount-state"' \
  "$local_dir/seaweedfs-csi-values.yaml" >/dev/null

printf 'TokenVisor audit S3 CSI value checks passed\n'
