# KeyScribe — task front door. Run `make` (or `make help`) to list everything.
# The scripts under ./ and scripts/ stay the implementation; this just makes them
# discoverable and gives a uniform interface. Full detail: BUILD.md.
.DEFAULT_GOAL := help
.PHONY: help build run release publish ship cask test test-kit test-kit-asan test-release-tools test-connector test-pi-connector test-omp-connector test-copilot-connector test-bb-plugin test-stream-deck-example stream-deck-plugin check-bb-sdk check-upstream test-ultimate-connector test-roam-plugin test-roam-live test-ultimate-live test-ultimate-page-smoke test-agents test-codex-connector check-deps check-catalog-contract check check-min-xcode capture-probe fix-deps preflight preflight-pre setup reset-permissions verify icon clean patch minor major beta cheatsheet test-cheatsheet voice-kit publish-voice-kit test-voice-kit voice-replay voice-soak

help: ## List available targets
	@grep -hE '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

build: ## Build the dev app (KeyScribeDev.app, self-signed; isolated from a prod install)
	./make-app.sh

run: build ## Build then launch the dev app
	open ./KeyScribeDev.app

# Bump can be positional (make release patch) or an explicit version (make release BUMP=vX.Y.Z).
# When positional, it shows up as a goal in MAKECMDGOALS; pluck it out and feed it to release.sh.
BUMP ?= $(filter patch minor major beta,$(MAKECMDGOALS))
release: ## Cut a release: make release patch | minor | major | beta   (or BUMP=vX.Y.Z[-beta.N]; bare = re-run current tag)
	./release.sh $(BUMP)

# No-op stubs so `make release patch` treats 'patch' as the bump arg, not an unknown target to build.
patch minor major beta:
	@:

publish: ## Publish the built+verified release: push tag + GitHub release (auto-notes) + cask + tap
	./scripts/publish.sh

ship: ## Fail-fast pre-notarize gate, build+notarize, human smoke, then publish: make ship patch|minor|major|beta
	$(MAKE) preflight-pre && $(MAKE) release BUMP="$(BUMP)" && ./scripts/preflight.sh && $(MAKE) publish

cask: ## Refresh the Homebrew cask in ../homebrew-tap from the built DMG (then commit+push the tap)
	./scripts/update-cask.sh

# SwiftPM's build system is pinned rather than left to the toolchain default — Swift 6.4 flips it to
# `swiftbuild`, which moves products and pulls MLX's Metal shaders into the build. Lazy `=` so the
# probe only runs for targets that reference it. Why: scripts/swiftpm-build-system.sh.
BUILD_SYSTEM = $(shell ./scripts/swiftpm-build-system.sh test)
BUILD_LOCK = ./scripts/build-lock.py
KEYSCRIBE_JOBS ?= $(shell $(BUILD_LOCK) --jobs)

export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH ?= 8

test: ## Run the full suite, at most 8 tests at a time (FILTER=<regex> narrows). Stall samples go to .build/test-stalls/.
	./scripts/name-failed-tests.sh $(BUILD_LOCK) ./scripts/catch-test-stalls.py swift test -j $(KEYSCRIBE_JOBS) $(BUILD_SYSTEM) $(if $(FILTER),--filter '$(FILTER)')

check: test-cheatsheet test check-min-xcode ## Before calling a change done: the cheat sheet's pages, the full suite, then the build with the oldest supported Xcode (needs uv)

.PHONY: verify-agents verify-agents-unit verify-agents-preflight test-verification check-diff
verify-agents: ## Complete agent gate: unit and connector suites, isolated app build, every live agent and Ultimate's native matrix (moves focus; uses models)
	timeout --kill-after=45s 18000 python3 -B scripts/verify_agents.py $(if $(CHECKS),--only '$(CHECKS)') $(if $(FORCE),--force) $(if $(JOBS),--jobs '$(JOBS)')

verify-agents-unit: ## Run all unit and connector suites with bounded jobs and failure bundles, without live agents
	timeout --kill-after=45s 3300 python3 -B scripts/verify_agents.py --profile unit $(if $(CHECKS),--only '$(CHECKS)') $(if $(FORCE),--force) $(if $(JOBS),--jobs '$(JOBS)')

verify-agents-preflight: ## Check tools, logins, Metal toolchain and env for agent verification without running tests or moving focus
	timeout 60 python3 -B scripts/verify_agents.py --preflight $(if $(CHECKS),--only '$(CHECKS)')

test-verification: ## Check verification scheduling, cache invalidation, deadlines and failure receipts
	timeout 60 ./scripts/own-temp.py python3 -B scripts/test_verification.py

check-diff: ## Check uncommitted diff for stray code comments, AI attributions and leaked scratch folders
	timeout 30 python3 -B scripts/check_diff.py --check-scratch

test-kit: ## Run only the KeyScribeKit tests, without building the engine stack (FILTER=<regex> narrows)
	./scripts/name-failed-tests.sh $(BUILD_LOCK) swift test -j $(KEYSCRIBE_JOBS) --package-path "$$(./scripts/kit-package.sh)" $(BUILD_SYSTEM) $(if $(FILTER),--filter '$(FILTER)')

test-kit-asan: ## Run the KeyScribeKit tests under AddressSanitizer, in their own build folder (FILTER=<regex> narrows)
	./scripts/name-failed-tests.sh $(BUILD_LOCK) swift test -j $(KEYSCRIBE_JOBS) --package-path "$$(./scripts/kit-package.sh)" --scratch-path .build/kit-asan --sanitize=address $(BUILD_SYSTEM) $(if $(FILTER),--filter '$(FILTER)')

test-release-tools: ## Check the release version math, the update feed, and preflight's sleep handling
	./scripts/own-temp.py python3 -B scripts/test_release_tools.py
	./scripts/own-temp.py python3 -B scripts/test_sleep_note.py

test-connector: ## Run the Claude Code connector's behavior tests (needs the claude CLI; never needed to build)
	./scripts/test-claude-connector.sh

test-pi-connector: ## Run the Pi connector's behavior tests (needs Node 22.18 or later; never needed to build)
	./scripts/test-extension-connector.sh pi

test-omp-connector: ## Run the omp connector's behavior tests (needs Node 22.18 or later; never needed to build)
	./scripts/test-extension-connector.sh omp

test-copilot-connector: ## Run the GitHub Copilot connector’s behavior tests (needs Node 22.18 or later; never needed to build)
	./scripts/test-extension-connector.sh copilot

test-bb-plugin: ## Run the bb plugin's behavior tests (needs Node 22.18 or later; never needed to build)
	./scripts/test-bb-plugin.sh

test-stream-deck-example: ## Run the Stream Deck example plugin's tests (needs Node 20.5.1 or later; never needed to build)
	./scripts/test-stream-deck-example.sh

stream-deck-plugin: ## Write the Stream Deck example as a .streamDeckPlugin file that installs on double-click ([OUT=<path>]; needs npm and network)
	./scripts/package-stream-deck-example.sh

check-bb-sdk: ## Type-check the bb plugin against bb's published plugin SDK ([VERSION=<version>|latest]; default the pinned one; needs npm and network)
	./scripts/check-bb-plugin-sdk.sh $(VERSION)

check-upstream: ## Check the Ultimate extension and bb plugin against the hosts' latest upstream (ULTIMATE_NODE=<node with pnpm>; needs network)
	./scripts/check-upstream.sh

test-ultimate-connector: ## Run the Ultimate connector's behavior tests (needs Node 22.18 or later; never needed to build)
	./scripts/test-ultimate-connector.sh

test-roam-plugin: ## Run the Pi Roam plugin's behavior tests (needs Node 22.18 or later; never needed to build)
	./scripts/test-roam-plugin.sh

test-roam-live: ## Drive a scratch Pi Roam through the plugin with a scripted model, then its page in headless Chrome (PI_ROAM_BIN=<pi-roam>; no account, no screen; ROAM_PLUGINS=<folder> adds plugins such as Ultimate's)
	timeout 600 node Tests/RoamPlugin/e2e/live.ts
	timeout 400 node Tests/RoamPlugin/e2e/page.ts

test-ultimate-live: ## Drive a real headless Ultimate through the connector (ULTIMATE_CLONE=<clone>, ULTIMATE_NODE=<node 26>; spends a few cents of the model ULTIMATE_MODEL names)
	timeout 600 "$${ULTIMATE_NODE:-node}" Tests/UltimateConnector/e2e/live.ts

test-ultimate-page-smoke: ## Load Ultimate's page in headless Chrome and check what the extension's page half reports (ULTIMATE_CLONE=<clone>, ULTIMATE_NODE=<node 26>; no model, no screen)
	timeout 400 "$${ULTIMATE_NODE:-node}" Tests/UltimateConnector/e2e/page-smoke.ts

test-agents: ## Run the agent conformance exercises against a real agent: make test-agents AGENT=codex|all [ONLY=D1,R1] [FAIL_FAST=1] [REPEAT=N] [KEEP=1] [OFFSCREEN=1]
	timeout 5400 node Tests/AgentConformance/run.ts --agent '$(AGENT)' $(if $(ONLY),--only '$(ONLY)') $(if $(FAIL_FAST),--fail-fast) $(if $(REPEAT),--repeat '$(REPEAT)') $(if $(KEEP),--keep)

.PHONY: test-ultimate-page
test-ultimate-page: ## Run Ultimate's native-window conformance matrix ([ONLY=<regex>] [TARGETS=main,side] [FAIL_FAST=1] [REPEAT=N] [KEEP=1])
	timeout 1800 "$${ULTIMATE_NODE:-node}" Tests/AgentConformance/ultimate-page.ts $(if $(ONLY),--only '$(ONLY)') $(if $(TARGETS),--targets '$(TARGETS)') $(if $(FAIL_FAST),--fail-fast) $(if $(REPEAT),--repeat '$(REPEAT)') $(if $(KEEP),--keep)

voice-kit: ## Build the voice kit to hand out: make voice-kit [STUDY=accents] [APP=Name] → voice-kit/dist/
	zsh voice-kit/package.sh $(if $(APP),--app '$(APP)') $(STUDY)

publish-voice-kit: ## Upload every study's kit to the fixed-link `voice-kit` GitHub release
	zsh voice-kit/publish.sh

test-voice-kit: ## Check the voice kit's recorder and packager without an app or a microphone
	zsh voice-kit/test.sh

voice-replay: ## Build the tool that names which natural-voice step came back empty in a kept reply (scripts/voice-replay/README.md)
	$(BUILD_LOCK) xcrun swift build -c release -j $(KEYSCRIBE_JOBS) --package-path scripts/voice-replay
	@echo "Built scripts/voice-replay/.build/release/voice-replay"

voice-soak: ## Build the soak harness that renders spoken replies over hours to catch the natural voice's empty steps (scripts/voice-soak/README.md)
	$(BUILD_LOCK) xcrun swift build -c release -j $(KEYSCRIBE_JOBS) --package-path scripts/voice-soak
	@echo "Built scripts/voice-soak/.build/release/voice-soak"

test-codex-connector: ## Run the Codex plugin's hook and read-aloud executable tests (never needed to build)
	./scripts/test-codex-connector.sh

check-deps: ## Detect upstream dependency mutation (moved tags, re-uploaded binary assets)
	./scripts/check-binary-artifacts.py

check-catalog-contract: ## Run the test suite against a restrictive stand-in AI service catalog (downstream swap contract)
	./scripts/check-catalog-contract.sh

check-min-xcode: ## Build the package, tests, and release app library with the oldest supported Xcode, installed beside the current one
	./scripts/check-min-xcode.sh

PAPER ?= letter
cheatsheet: ## Build the printable voice cheat sheet (PAPER=letter or a4; needs uv)
	uv run --no-project --with-requirements scripts/cheatsheet-requirements.txt python scripts/cheatsheet.py --paper $(PAPER) --output output/pdf/keyscribe-cheat-sheet-$(PAPER).pdf

test-cheatsheet: ## Check PDF rendering, page breaks, links, and table continuation (needs uv)
	uv run --no-project --with-requirements scripts/cheatsheet-requirements.txt --with pypdf==7.0.1 python scripts/test_cheatsheet.py

capture-probe: ## Check audio capture for dropped audio: build KeyScribeDev.app if stale, run its --capture-probe, exit 0 clean, 1 suspect, 2 not measured
	./scripts/capture-probe.sh

fix-deps: ## Clear SwiftPM's stale binary-artifact caches after an upstream asset changed
	./scripts/clear-binary-artifact-cache.sh

preflight: ## Release gate: automated build/packaging + functional checks, then human smoke (writes the publish stamp)
	./scripts/preflight.sh

preflight-pre: ## Fail-fast: swift test + Tier B on the dev build BEFORE notarizing (caches into the full run)
	./make-app.sh && ./scripts/preflight.sh --pre --dev

setup: ## One-time: create the 'KeyScribe Local' signing cert (so dev TCC grants persist)
	./scripts/setup-dev-signing.sh

reset-permissions: ## Wipe + re-grant the dev app's TCC permissions (Mic/Accessibility)
	./scripts/reset-permissions.sh

verify: ## Interactive manual-verification checklist (mic, cloud rewrite, paste)
	./scripts/verify-live.sh

icon: ## Regenerate Resources/AppIcon.icns from scripts/render_app_icon.swift
	@set -e; tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; set=$$tmp/AppIcon.iconset; mkdir -p $$set; \
		swift scripts/render_app_icon.swift $$tmp/icon.png; \
		for s in 16 32 128 256 512; do d=$$((s * 2)); \
			sips -z $$s $$s $$tmp/icon.png --out $$set/icon_$${s}x$${s}.png    >/dev/null; \
			sips -z $$d $$d $$tmp/icon.png --out $$set/icon_$${s}x$${s}@2x.png >/dev/null; \
		done; \
		iconutil -c icns $$set -o Resources/AppIcon.icns; \
		echo "wrote Resources/AppIcon.icns"

clean: ## Remove build artifacts (.build, the generated Xcode project, the .app bundles, the release DMG)
	rm -rf .build App/KeyScribe.xcodeproj KeyScribe.app KeyScribeDev.app KeyScribe-*.dmg
