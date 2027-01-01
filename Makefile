SHELL := /bin/sh

PROJECT_ROOT := $(CURDIR)
SWIFT_FORMAT ?= $(shell xcrun --find swift-format 2>/dev/null)

.PHONY: test build build-release run guard lint format smoke-contract color-contract button-contract native-control-contract card-contract shell-contract theme-surface-contract naming-contract private-names resource-contract design-contract plugin-host-contract icon-contract perf-contract check package plugin-host

test:
	# Native UI fixtures share the main actor; serialize to keep their deadlines meaningful.
	. Scripts/appintents.sh && reset_stale_metal_cache && swift_with_build_jobs test --no-parallel --disable-automatic-resolution

PLUGIN_HOST := Sources/Herm/Resources/DesktopPluginHost/sdk/host.js
PLUGIN_HOST_INPUTS := $(wildcard Scripts/desktop-plugin-host/herm/*) Scripts/desktop-plugin-host/build.ts Scripts/desktop-plugin-host/HERMES_REVISION

plugin-host:
	@$(MAKE) "$(PLUGIN_HOST)" || echo 'warning: could not build the desktop plugin host.' >&2

$(PLUGIN_HOST): $(PLUGIN_HOST_INPUTS)
	Scripts/build-desktop-plugin-host.sh

build: plugin-host
	. Scripts/appintents.sh && reset_stale_metal_cache && swift_with_build_jobs build --disable-automatic-resolution

# Same flags as Scripts/package-app.sh, so packaging reuses this build instead of recompiling.
build-release:
	. Scripts/appintents.sh && swift_build_with_appintents -c release --disable-automatic-resolution

run:
	Scripts/run-debug-app.sh

lint:
	@test -n "$(SWIFT_FORMAT)" || (echo "swift-format is required; install Xcode Command Line Tools or set SWIFT_FORMAT" >&2; exit 1)
	"$(SWIFT_FORMAT)" lint --strict --parallel --recursive Sources Tests

format:
	@test -n "$(SWIFT_FORMAT)" || (echo "swift-format is required; install Xcode Command Line Tools or set SWIFT_FORMAT" >&2; exit 1)
	"$(SWIFT_FORMAT)" format --in-place --parallel --recursive Sources Tests

smoke-contract:
	sh -n Scripts/run-debug-app.sh Scripts/build-and-run-app.sh
	. Scripts/appintents.sh && swift_with_build_jobs test --disable-automatic-resolution --filter WorkflowAccessibilityIdentifierTests

color-contract:
	python3 Scripts/test-color-contract.py
	python3 Scripts/check-colors.py

card-contract:
	python3 Scripts/test-card-contract.py
	python3 Scripts/check-card-contract.py

perf-contract:
	python3 Scripts/test-perf-contract.py
	python3 Scripts/check-perf-contract.py

shell-contract:
	python3 Scripts/check-shell-contract.py

theme-surface-contract:
	python3 Scripts/check-theme-surface-contract.py

button-contract:
	python3 Scripts/test-button-contract.py
	python3 Scripts/check-button-contract.py

native-control-contract:
	python3 Scripts/test-native-controls.py
	python3 Scripts/check-native-controls.py

design-contract:
	python3 Scripts/test-design-doc.py
	python3 Scripts/check-design-doc.py

private-names:
	python3 Scripts/check-private-names.py

naming-contract:
	python3 Scripts/test-naming-contract.py
	python3 Scripts/check-naming-contract.py

plugin-host-contract:
	python3 Scripts/check-plugin-host.py

# SwiftPM's Bundle.module traps in packaged apps; resources go through Bundle.herm.
resource-contract:
	@! grep -rn 'Bundle\.module' Sources --include='*.swift' | grep -v '^Sources/Herm/App/HermResources.swift:' || \
		{ echo 'Use Bundle.herm instead of Bundle.module (it crashes outside the build machine).'; exit 1; }
	python3 Scripts/check-drag-types.py

# The sparkle glyph reads as generic AI decoration; name the concrete thing instead.
icon-contract:
	@! grep -rnE '(^|[^A-Za-z0-9_])\.sparkle\b|"sparkles?"' Sources --include='*.swift' | grep -v '^Sources/Herm/DesignSystem/PhosphorIcons.swift:' || \
		{ echo 'Do not use the sparkle icon; pick one that names the action or object.'; exit 1; }

guard: color-contract button-contract native-control-contract card-contract shell-contract theme-surface-contract naming-contract private-names design-contract plugin-host-contract resource-contract icon-contract perf-contract lint
	git diff --check

check: guard test smoke-contract build-release
	git diff --check

package: $(PLUGIN_HOST)
	Scripts/package-app.sh $(VERSION)
