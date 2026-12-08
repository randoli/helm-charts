# Development

## Publishing a new chart version

Releases are automated. Push your changes to `main` and `.github/workflows/release.yaml` will package the chart, create a GitHub Release with the tarball as an asset, update `index.yaml` on the `gh-pages` branch, and push to GHCR.

To cut a release:

1. Bump `version` in `charts/randoli-agent/Chart.yaml` (and any wrapper `Chart.yaml` you changed).
2. If you touched a wrapper, run `helm dependency update charts/<name>` and `helm package charts/<name> -d charts/randoli-agent/charts/` so the bundled tarball is current.
3. Commit and push to `main`.

## values.schema.json

`charts/randoli-agent/values.schema.json` is generated from `values.yaml`; never edit it by hand. After changing `values.yaml` run `make schema` and commit the result (CI fails on a stale schema). Types come from the defaults. Refine a field with a `# @schema` comment on the line above it, e.g. `# @schema enum: [a, b]`; several keywords go on one line separated by `;`.

Install the generator once with `make schema-plugin` (`scripts/install-schema-plugin.sh`). It downloads the pinned helm-values-schema-json release and checks it against the sha256 in `scripts/helm-values-schema-json.sha256` before installing it. Do not use `helm plugin install <git url>`: that downloads the binary without a checksum. If an older or unverified copy is installed, run `./scripts/install-schema-plugin.sh --reinstall`. To bump the plugin, change `VERSION` in the script, replace the `.sha256` file with the unix lines of the release's `helm-values-schema-json-checksum.sha`, and commit the regenerated schema with it. Annotation syntax: https://github.com/losisin/helm-values-schema-json/tree/v2.6.1/docs

### Annotation rules

The schema must accept every value the templates accept. A type inferred from a default is usually too narrow, so:

| Field kind | Annotation | Why |
|---|---|---|
| Defaults to `null` or is left empty (`key:`) | `type: [string, null]` (or the real type plus `null`) | otherwise the generator types it `null` and rejects every real value |
| Kubernetes quantity (`resources.*.cpu/memory`, `pvSize`, `shmSize`) | `type: [string, number]` | `500m` and `2Gi` are strings, `1`, `1.5` and `1073741824` are numbers |
| Integer the templates also accept as a string (ports, `fsGroup`, `maxConnections`, byte counts) | `type: [integer, string]; pattern: ^[0-9]+$` | `--set-string` and `port: "5432"` give strings; the pattern still rejects `five` |
| `image.tag` | `type: [string, integer]` | `--set image.tag=20240101` gives an integer. Unquoted float tags in a values file stay rejected: YAML reads `17.10` as `17.1` |
| Ratio such as `traceSampleRatio` | `type: [string, number]` | written as `0.5` in values files |
| Boolean | `type: [boolean, string]; enum: [true, false, "true"]` | Helm ignores a non-bool tag/condition (and warns), so the dependency stays enabled and `--set-string x=true` works. `"false"` is rejected on purpose: it leaves the stack enabled, or is truthy in `if`. Flags that the templates only print (`tlsInsecureSkipVerify`, `automountServiceAccountToken`, ...) also allow `"false"` |
| Subchart values (`loki`, `lokiDistributed`, `prometheus`, `tempo`, `tempoDistributed`, `opentelemetry-operator`, `vectorOperator`, `securityScans`, `costManagement`, `sreAgent`, `network`, `vpa`) | `skipProperties: true` on the top-level key | an open object. These keys belong to the subchart: Helm validates them against the subchart's own schema where it has one, and the umbrella must not re-type them from its defaults. A new dependency gets the same annotation |

`global` stays typed: the subcharts read many globals the umbrella does not declare (`imageRegistry`, `clusterDomain`, `priorityClassName`, ...) and those pass because the schema never sets `additionalProperties: false`. The globals the umbrella declares and a subchart also reads (`imagePullSecrets`, `tolerations`, `nodeSelector`, `affinity`, `labels`, `annotations`, `openshift.enabled`) have the same type in both, and none of the vendored subchart schemas constrains `global`. Re-check this when adding a subchart.

The schema is deliberately not strict about unknown keys, because subchart values and free-form maps (`nodeSelector`, `annotations`, ...) are valid user input. The `randoli` CLI does its own strict key check on the values it generates.

### Compatibility test

`make test-schema-compat` (run `make subcharts` first; CI runs it in `validate.yaml`) renders every case in `scripts/schema-compat/cases.txt` twice: with `--skip-schema-validation`, which is what the chart accepts without a schema, and with the schema. A `pass` case that renders without the schema but fails with it is a regression. A `fail` case must be rejected by schema validation, which proves the schema still checks something. When a user reports that the schema rejects valid values, add the case there first, then fix the annotation. `./scripts/test-schema-compat.sh -v <name-filter>` runs a subset.

### Escape hatch for users

If the schema rejects values that worked before, users can install with `helm install|upgrade ... --skip-schema-validation` (Helm 3.16+) until a fixed chart is released. That flag skips the subcharts' schemas as well.

### Release note for the first release with the schema

Ship it as an rc first (e.g. `X.Y.Z-rc.1`) and run the customers' values files against it before the stable tag. Suggested note:

> **Values are now validated.** This chart ships a `values.schema.json`, so `helm install/upgrade/template/lint` check your values before rendering and fail with a message such as `agent.resources.limits.cpu: Invalid type`. Values that rendered before should still be accepted, except for ones that were silently misread, which are now rejected: a non-boolean in a boolean field (for example `--set-string tags.costManagement=false`, which left the cost-management stack enabled) and an unquoted numeric image tag such as `tag: 17.10`. If valid values are rejected, report it and use `--skip-schema-validation` (Helm 3.16+) as a workaround.

## Local dry-run

```
make package        # rebuilds wrappers and packages randoli-agent locally
make template       # renders templates with all feature tags enabled
make lint           # helm lint on the umbrella chart
```

The local `.tgz` is for inspection only — do not commit it, and do not regenerate a root-level `index.yaml`. The published index lives on the `gh-pages` branch and is maintained by CI.
