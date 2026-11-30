# Single-Node Mode

This chart supports a non-HA single-node deployment mode for fresh installs.

## Important Limits

- Single-node mode is install-time only.
- HA -> single-node and single-node -> HA conversion is not supported.
- `clickhouse.shardsCount > 1` is not validated/tested in this mode.

## Install

Follow the [recommended install flow](../README.md#recommended-install-flow) and use the `values build --mode single-node` command in the values step. For a local development cluster, start with the [k3d guide](K3D.md).

## What Changes In Single-Node Mode

- `deployment.mode=single-node`
- `global.minNodesRequired=1`
- ClickHouse runs standalone (`clickhouse.standalone=true`)
- ClickHouse keeper replicas are disabled (`clickhouse.keeperReplicas=0`)
- ClickHouse cluster replica count is `1`
- ClickHouse init job and EMU/Starling waiters disable cluster-count checks
- VictoriaMetrics/VictoriaLogs topology is reduced to single target replicas
- Dragonfly replica count is reduced to `1`

## Verify After Install

```bash
kubectl -n tokenvisor get pods
kubectl -n tokenvisor get job clickhouse-init-db
kubectl -n tokenvisor get clickhouseinstallation
```

Expected:

- No keeper pods/resources
- ClickHouse init job completes
- EMU/Starling/Studio pods become Ready
