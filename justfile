# OurTube task runner. `just` lists recipes. Every recipe is safe to run from any cwd.
set shell := ["bash", "-euo", "pipefail", "-c"]

root      := justfile_directory()
workspace := root + "/OurTube.xcworkspace"
package   := root + "/OurTubeIOS"
derived   := env_var_or_default("SMARTTUBE_DERIVED_DATA", env_var("HOME") + "/DevTemp/ourtube/derived-data/xcode")
# Single source of truth for the target simulator. Override: `just sim="iPhone 17" test-ui`.
sim       := env_var_or_default("SMARTTUBE_SIM", "iPhone 17")
tv_sim    := env_var_or_default("SMARTTUBE_TV_SIM", "Apple TV")
workers   := "3"   # 16 GB Mac Mini ceiling; 5 stalls clone boot (docs/running-tests.md)

default:
    @just --list

# --- quality gates ---------------------------------------------------------
format:
    xcrun swift-format format --in-place --recursive --configuration {{root}}/.swift-format {{package}}/Sources {{package}}/Tests {{root}}/OurTubeApp/Sources {{root}}/OurTubeApp/UITests "{{root}}/OurTubeApp/OurTubeTV"

format-check:
    xcrun swift-format lint --strict --recursive --configuration {{root}}/.swift-format {{package}}/Sources {{package}}/Tests {{root}}/OurTubeApp/Sources {{root}}/OurTubeApp/UITests "{{root}}/OurTubeApp/OurTubeTV"

lint:
    cd {{root}} && swiftlint lint --strict --baseline .swiftlint.baseline --config .swiftlint.yml

lint-baseline:
    cd {{root}} && swiftlint lint --write-baseline .swiftlint.baseline --config .swiftlint.yml || true

secrets-check:
    cd {{root}} && scripts/check-no-secrets.sh

doc-links:
    cd {{root}} && scripts/check-doc-links.sh

# --- free Apple ID builds -----------------------------------------------------
# Switch paid-only entitlements (iCloud sync) off/on in the working tree. docs/how-to/free-account-build.md
free-account mode="status":
    scripts/free-account.sh {{mode}}

# --- build & test ------------------------------------------------------------
build:
    xcodebuild build -workspace {{workspace}} -scheme OurTube -destination "platform=iOS Simulator,name={{sim}}" -derivedDataPath {{derived}} CODE_SIGNING_ALLOWED=NO -quiet

build-tvos:
    xcodebuild build -workspace {{workspace}} -scheme "OurTubeTV" -destination "platform=tvOS Simulator,name={{tv_sim}}" -derivedDataPath {{derived}} CODE_SIGNING_ALLOWED=NO -quiet

test-unit:
    cd {{package}} && swift test --parallel 2>&1 | tail -30

# filter: `just test-unit-filter HLSManifestParserTests`
test-unit-filter name:
    cd {{package}} && swift test --filter {{name}} 2>&1 | tail -40

# Runs the package tests on the iOS simulator (the shipping slice); `swift test` now builds on macOS but host runs are not what ships.
# serial: view-model suites starve each other when run in parallel
test-unit-sim:
    cd {{package}} && xcodebuild test -scheme OurTubeIOS-Package -destination "platform=iOS Simulator,name={{sim}}" CODE_SIGNING_ALLOWED=NO -parallel-testing-enabled NO 2>&1 | grep -E "error:|✘|TEST (SUCCEEDED|FAILED)|Test run with" | tail -40

# temporary until WS3-T3.4 adds the Smoke/Live test plans
test-ui-legacy:
    mkdir -p "$HOME/DevTemp/ourtube/logs"
    xcodebuild test -workspace {{workspace}} -scheme OurTube -destination "platform=iOS Simulator,name={{sim}}" -derivedDataPath {{derived}} -parallel-testing-enabled YES -maximum-parallel-testing-workers {{workers}} -only-testing:OurTubeUITests 2>&1 | tee $HOME/DevTemp/ourtube/logs/ourtube-parallel-test.log | grep -E "Test Case|TEST SUCCEEDED|TEST FAILED|error:" | tail -40

test-smoke:
    mkdir -p "$HOME/DevTemp/ourtube/logs"
    xcodebuild test -workspace {{workspace}} -scheme OurTube -testPlan Smoke -destination "platform=iOS Simulator,name={{sim}}" -derivedDataPath {{derived}} -parallel-testing-enabled YES -maximum-parallel-testing-workers {{workers}} -resultBundlePath $HOME/DevTemp/ourtube/logs/ourtube-smoke.xcresult CODE_SIGNING_ALLOWED=NO 2>&1 | tee $HOME/DevTemp/ourtube/logs/ourtube-smoke.log | grep -E "Test Case|TEST SUCCEEDED|TEST FAILED|error:" | tail -40

test-ui:
    mkdir -p "$HOME/DevTemp/ourtube/logs"
    xcodebuild test -workspace {{workspace}} -scheme OurTube -testPlan Live -destination "platform=iOS Simulator,name={{sim}}" -derivedDataPath {{derived}} -parallel-testing-enabled YES -maximum-parallel-testing-workers {{workers}} -resultBundlePath $HOME/DevTemp/ourtube/logs/ourtube-live.xcresult 2>&1 | tee $HOME/DevTemp/ourtube/logs/ourtube-live.log | grep -E "Test Case|TEST SUCCEEDED|TEST FAILED|error:" | tail -60

# run one UI test: `just test-ui-one OurTubeUITests/PlayerControlsUITests/testPlayPause`
test-ui-one id:
    xcodebuild test -workspace {{workspace}} -scheme OurTube -destination "platform=iOS Simulator,name={{sim}}" -derivedDataPath {{derived}} -only-testing:{{id}} 2>&1 | grep -E "Test Case|TEST SUCCEEDED|TEST FAILED|error:" | tail -20

# CI runs the package tests on the simulator (the iOS slice that ships), not on the macOS host.
ci: secrets-check doc-links format-check lint test-unit-sim
    @echo "CI gate passed"

# regenerate the Unreleased section of CHANGELOG.md from Conventional Commits since the last tag
changelog:
    git-cliff --config {{root}}/cliff.toml --unreleased --prepend {{root}}/CHANGELOG.md

# --- metrics (ratchet, see docs/adr/0001) -------------------------------------
metrics:
    @echo "largest files:"; find {{package}}/Sources -name '*.swift' -exec wc -l {} + | sort -rn | head -11
    @echo "AGENTS.md bytes/lines:"; wc -c -l {{root}}/AGENTS.md
    @echo "a11y literals:"; grep -rho 'accessibilityIdentifier("' --include='*.swift' {{package}}/Sources {{root}}/OurTubeApp/Sources | wc -l
    @echo "sleep( in UITests:"; grep -rhoE '\bsleep\(' {{root}}/OurTubeApp/UITests | wc -l
    @echo "XCTSkip:"; grep -rho 'XCTSkip' {{root}}/OurTubeApp/UITests | wc -l
    @echo ".shared reads in Views:"; grep -rho '\.shared\b' --include='*.swift' {{package}}/Sources/OurTubeIOS/Views | wc -l
    @echo "mirror tests:"; grep -rli 'mirror' {{package}}/Tests | wc -l
