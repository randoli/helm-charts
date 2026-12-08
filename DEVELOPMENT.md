# Development

## Publishing a new chart version

Releases are automated. Push your changes to `main` and `.github/workflows/release.yaml` will package the chart, create a GitHub Release with the tarball as an asset, update `index.yaml` on the `gh-pages` branch, and push to GHCR.

To cut a release:

1. Bump `version` in `charts/randoli-agent/Chart.yaml` (and any wrapper `Chart.yaml` you changed).
2. If you touched a wrapper, run `helm dependency update charts/<name>` and `helm package charts/<name> -d charts/randoli-agent/charts/` so the bundled tarball is current.
3. Commit and push to `main`.

## values.schema.json

`charts/randoli-agent/values.schema.json` is generated from `values.yaml`; never edit it by hand. After changing `values.yaml` run `make schema` and commit the result (CI fails on a stale schema). Types come from the defaults. Refine a field with a `# @schema` comment on the line above it, e.g. `# @schema enum: [a, b]`.

**Any key that defaults to `null` or empty needs `# @schema type: [string, null]` (or the right type)**, otherwise the generator types it as `null` and Helm rejects real values.

Install the generator once: `helm plugin install https://github.com/losisin/helm-values-schema-json.git --version 2.6.1`. Annotation syntax: https://github.com/losisin/helm-values-schema-json

The schema is deliberately not strict about unknown keys, because subchart values and free-form maps (`nodeSelector`, `annotations`, ...) are valid user input. The `randoli` CLI does its own strict key check on the values it generates.

## Local dry-run

```
make package        # rebuilds wrappers and packages randoli-agent locally
make template       # renders templates with all feature tags enabled
make lint           # helm lint on the umbrella chart
```

The local `.tgz` is for inspection only — do not commit it, and do not regenerate a root-level `index.yaml`. The published index lives on the `gh-pages` branch and is maintained by CI.
