#!/bin/bash
# Internal worker. local-ci.py supplies a clean checkout and a private scratch directory.
set -euo pipefail
job=$1
out=${2:?missing scratch directory}
test -d "$out"
export LANGSMITH_TRACING=false LANGCHAIN_TRACING_V2=false LOUNGE_KILLS=100
export LOUNGE_HOME="$out/home" CARGO_BUILD_JOBS=3
unset PYTHONPATH CONDA_PREFIX LOUNGE_MODEL_ROUTES LOUNGE_LIVE_DECISION LOUNGE_MODEL LOUNGE_REF
unset GH_TOKEN GITHUB_TOKEN OPENAI_API_KEY ANTHROPIC_API_KEY LANGSMITH_API_KEY LANGCHAIN_API_KEY
set -x

install_lounge() {
    python3.12 -m venv .venv
    source .venv/bin/activate
    cd lounge
    python -m pip install --require-hashes -r requirements.lock
    python -m pip install maturin==1.16.0 "$@"
}

case "$job" in
apps)
    brew list --versions python@3.14
    xcodebuild -version
    swift --version
    python3 -B Scripts/check_product_english.py
    MACLOUNGE_REQUIRE_PREVIEW=1 python3 -B -m unittest discover -s Tests/Release
    mkdir "$out/pictures"
    MACLOUNGE_PICTURES="$out/pictures" MACLOUNGE_SIMCTL_SET_TEST=1 swift test -j 4
    xcodegen generate
    build=(xcodebuild -jobs 4 -derivedDataPath "$out/dd" -project MacLounge.xcodeproj)
    "${build[@]}" -quiet -scheme MacLoungeMac -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
    "${build[@]}" -quiet -scheme MacLoungePhone -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
    sim=$(xcrun simctl create "MacLounge CI ${out##*/}" com.apple.CoreSimulator.SimDeviceType.iPhone-16 "${CI_IOS_RUNTIME:-com.apple.CoreSimulator.SimRuntime.iOS-27-2}")
    cleanup_sim() {
        xcrun simctl shutdown "$sim" || true
        xcrun simctl delete "$sim"
    }
    trap cleanup_sim EXIT
    xcrun simctl boot "$sim"
    xcrun simctl bootstatus "$sim"
    sleep 30
    "${build[@]}" -scheme MacLoungePhone -destination "id=$sim" -parallel-testing-enabled NO \
        -resultBundlePath "$out/Phone.xcresult" CODE_SIGN_IDENTITY=- test
    "${build[@]}" -quiet -scheme MacLoungePhone -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
    ;;
socket)
    swift build --target MacLoungeKit
    install_lounge
    maturin develop --locked
    cargo build --locked -p cottaged
    python tests/swift_socket.py
    ;;
replay)
    install_lounge pytest
    cargo fmt --check
    cargo test --workspace --locked
    cargo build --locked -p cottaged
    node -e 'if (process.versions.node.split(".")[0] !== "22") process.exit(1)'
    node -v
    (cd canvas && npm ci && npm run build && npx playwright install --with-deps chromium)
    maturin develop --locked --extras eval
    python -m pip check
    python -m pytest -qs -rs
    LOUNGE_REF=1 python -m pytest tests/test_expression.py
    (cd canvas && bash check.sh)
    lounge eval --out "$out/synthetic"
    lounge eval --engine langsmith-local --out "$out/local-evaluation"
    ;;
docker)
    cd lounge
    tag="maclounge:ci-${out##*/}"
    docker build -t "$tag" .
    trap 'docker image rm "$tag"' EXIT
    mkdir "$out/export"
    docker run --rm --user "$(id -u):$(id -g)" --network none -v "$out/export:/out" "$tag" lounge run --replay --fixtures demo
    python3.12 tests/check_export.py "$out/export/runs.jsonl"
    ;;
*) exit 64 ;;
esac
