CHART_DIR  := charts/randoli-agent
CHART_NAME := randoli-agent
VERSION    := $(shell awk '/^version:/ {print $$2}' $(CHART_DIR)/Chart.yaml)

.PHONY: all subcharts check-deps schema-plugin schema check-schema test-schema-compat package lint template clean help

# Releases are published by .github/workflows/release.yaml on push to main:
# chart-releaser-action creates a GitHub Release per tarball and updates
# index.yaml on the gh-pages branch. These targets are for local builds
# and dry-runs only — do not regenerate index.yaml here.
all: package

## subcharts: rebuild every wrapper subchart into randoli-agent/charts/
subcharts:
	./scripts/build-subcharts.sh

## check-deps: assert declared dependency versions match the vendored subcharts
check-deps:
	./scripts/check-subchart-versions.sh

## schema-plugin: install the pinned, checksum-verified helm schema plugin (scripts/install-schema-plugin.sh)
schema-plugin:
	./scripts/install-schema-plugin.sh

## schema: regenerate values.schema.json from values.yaml (needs the plugin: `make schema-plugin`)
schema:
	cd $(CHART_DIR) && helm schema

## check-schema: fail if values.schema.json is out of date with values.yaml
check-schema: schema
	git diff --exit-code -- $(CHART_DIR)/values.schema.json

## test-schema-compat: assert the schema accepts every value the chart renders without it (needs `make subcharts`)
test-schema-compat:
	./scripts/test-schema-compat.sh

## package: package randoli-agent into $(CHART_NAME)-$(VERSION).tgz
package: subcharts check-deps
	helm package $(CHART_DIR)

## lint: lint the umbrella chart
lint:
	helm lint $(CHART_DIR)

## template: dry-run render with all feature tags enabled
template:
	helm template randoli $(CHART_DIR) \
		--set tags.observability=true \
		--set tags.costManagement=true \
		--set tags.security=true

## clean: remove the packaged tarball for the current version
clean:
	rm -f $(CHART_NAME)-$(VERSION).tgz

help:
	@grep -E '^## ' $(MAKEFILE_LIST) | sed 's/## /  /'
