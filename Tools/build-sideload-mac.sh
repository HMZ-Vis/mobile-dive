#!/bin/bash
# Experimental Mobile Dive unsigned external-VPN edition for a physical iPhone.
# No signing credentials, paid services, uploads or release creation.
# Run from a git checkout of the authorized HMZ-Vis/mobile-dive fork.
# This builds a clean copy of the committed revision, never changes your checkout.
set -euo pipefail
if [[ ${1:-} == --help ]]; then
    echo "Usage: bash Tools/build-sideload-mac.sh [NEW_OUTPUT_DIRECTORY]"
    echo "Requires macOS, Xcode 27.3 with iOS SDK, Python 3, Homebrew/XcodeGen and rustup."
    echo "Produces an unsigned experimental IPA; SideStore signing and phone behavior require testing."
    exit 0
fi
[[ "$(uname -s)" == Darwin ]] || { echo "This fallback requires a Mac with Xcode." >&2; exit 1; }
root="$(cd "$(dirname "$0")/.." && pwd)"
git -C "$root" rev-parse --is-inside-work-tree >/dev/null
revision="$(git -C "$root" rev-parse HEAD)"
[[ -z "$(git -C "$root" status --porcelain --untracked-files=no)" ]] || {
    echo "Tracked local changes are present. Commit or use a fresh checkout; this script builds HEAD." >&2
    exit 1
}
command -v xcodebuild >/dev/null || { echo "Install Xcode 27.3 from Apple Developer first." >&2; exit 1; }
xcodebuild -version
xcodebuild -version | grep -Eq '^Xcode 27[.]3([.]|$)' || {
    echo "Select Xcode 27.3 first (for example with DEVELOPER_DIR)." >&2
    exit 1
}
xcodebuild -version -sdk iphoneos
xcrun --sdk iphoneos --show-sdk-path
command -v python3 >/dev/null
if ! command -v xcodegen >/dev/null; then
    command -v brew >/dev/null || { echo "Install Homebrew (brew.sh) or XcodeGen, then retry." >&2; exit 1; }
    brew install xcodegen
fi
if ! command -v rustup >/dev/null; then
    if command -v brew >/dev/null; then
        brew install rustup
    else
        echo "Install rustup from rustup.rs, then retry." >&2; exit 1
    fi
fi
rustup toolchain install 1.95.0 --profile minimal
rustup target add --toolchain 1.95.0 aarch64-apple-ios
export RUSTUP_TOOLCHAIN=1.95.0 CARGO_BUILD_JOBS=2
output="${1:-$HOME/Downloads/MobileDive-build-$(date +%Y%m%d-%H%M%S)}"
[[ ! -e "$output" ]] || { echo "Output path already exists: $output" >&2; exit 1; }
mkdir -p "$(dirname "$output")"
mkdir "$output"
output="$(cd "$output" && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/mobile-dive-build.XXXXXXXX")"
export RUNNER_TEMP="$work/temp"
mkdir "$RUNNER_TEMP"
git clone --quiet --no-hardlinks "$root" "$work/source"
git -C "$work/source" checkout --quiet --detach "$revision"
cd "$work/source"
echo "Build revision: $revision"
echo "Work directory (logs preserved on failure): $work"
echo "Output: $output"

# Run unmodified upstream offline tests
echo 'Run unmodified upstream offline tests'
set -euo pipefail
make test

# Adapt source for an external VPN and free signing
echo 'Adapt source for an external VPN and free signing'
set -euo pipefail
python3 - <<'PYCODE'
from pathlib import Path
project = Path("iOS/project.yml")
data = project.read_text()
# Only the independent fork receives these identifiers.
assert data.count("io.github.pallavag.skydive.live") == 3
data = data.replace("io.github.pallavag.skydive.live", "io.github.hmzvis.mobiledive")
for line in (
    "        com.apple.developer.networking.networkextension: [packet-tunnel-provider]\n",
    "        com.apple.developer.background-tasks.continued-processing.inference: true\n",
    "        com.apple.developer.kernel.increased-memory-limit: true\n",
):
    assert data.count(line) == 1, line
    data = data.replace(line, "")
project.write_text(data)
# The external-VPN edition must never call Network Extension
# management APIs: free provisioning may reject even a read.
# Keep the upstream consent and authenticated loopback probe.
route = Path("iOS/App/RecoveryTunnel.swift")
data = route.read_text().replace("io.github.pallavag.skydive.live", "io.github.hmzvis.mobiledive")
start = data.index("    func start(service:UInt16=")
end = data.index("    /// Apple's error domain and number", start)
data = data[:start] + """    func start(service:UInt16=FlightPort.usual,launch:Launch = .app) async throws {
        shared=false
        displaced=false
        try Task.checkCancellation()
        guard LoopbackProbe.hasVPN() else { throw FlightFault.vpnPermission }
        let returns:Bool
        if let loopback {returns=await loopback.value}
        else {returns=await LoopbackProbe.returns()}
        self.loopback=nil
        try Task.checkCancellation()
        guard returns else {throw FlightFault.vpnPermission}
        shared=true
    }
""" + data[end:]
start = data.index("    func remove() async throws {")
end = data.index("\n    }", start)+len("\n    }")
data = data[:start] + "    func remove() async throws { /* No owned VPN profile in this edition. */ }" + data[end:]
route.write_text(data)
PYCODE
git diff --check
git diff -- iOS/project.yml iOS/App/RecoveryTunnel.swift > "$RUNNER_TEMP/external-vpn.patch"

# Prepare native project using upstream script
echo 'Prepare native project using upstream script'
set -euo pipefail
FLIGHT_FETCH_LOCKED=1 bash Tools/prepare.sh
test -d build/TestFlight/src/MobileDive.xcodeproj

# Inspect generated targets and entitlement files
echo 'Inspect generated targets and entitlement files'
set -euo pipefail
mkdir -p "$RUNNER_TEMP/md-audit"
xcodebuild -project build/TestFlight/src/MobileDive.xcodeproj \
  -scheme MobileDive -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' -showBuildSettings -json \
  > "$RUNNER_TEMP/md-audit/settings.json"
python3 - <<'PY'
import json, os, pathlib, plistlib
root = pathlib.Path(os.environ["RUNNER_TEMP"]) / "md-audit"
rows = json.loads((root / "settings.json").read_text())
report = []
for row in rows:
    s = row["buildSettings"]
    item = {k: s.get(k) for k in ("TARGET_NAME", "PRODUCT_BUNDLE_IDENTIFIER",
            "IPHONEOS_DEPLOYMENT_TARGET", "CODE_SIGN_ENTITLEMENTS")}
    ent = s.get("CODE_SIGN_ENTITLEMENTS")
    if ent:
        p = pathlib.Path(ent)
        if not p.is_absolute():
            p = pathlib.Path(s["SRCROOT"]) / p
        with p.open("rb") as f:
            item["declared_entitlements"] = plistlib.load(f)
    report.append(item)
text = json.dumps(report, indent=2, default=str)
print(text)
(root / "entitlements.json").write_text(text + "\n")
PY

# Archive for physical iPhone (unsigned)
echo 'Archive for physical iPhone (unsigned)'
set -euo pipefail
xcodebuild -project build/TestFlight/src/MobileDive.xcodeproj \
  -scheme MobileDive -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$RUNNER_TEMP/MobileDive.xcarchive" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" archive

# Package experimental external-VPN IPA
echo 'Package experimental external-VPN IPA'
set -euo pipefail
OUT="$output"
STAGE="$RUNNER_TEMP/md-stage"
mkdir -p "$OUT" "$STAGE/Payload"
ARCHIVE="$RUNNER_TEMP/MobileDive.xcarchive/Products/Applications"
export ARCHIVE STAGE OUT
python3 - <<'PY'
import json, os, pathlib, plistlib, shutil
archive, stage, out = (pathlib.Path(os.environ[k]) for k in ("ARCHIVE", "STAGE", "OUT"))
apps = list(archive.glob("*.app"))
if len(apps) != 1:
    raise SystemExit(f"Expected exactly one iPhone application, got {apps}")
app = stage / "Payload" / apps[0].name
shutil.copytree(apps[0], app, symlinks=True)
def info(bundle):
    with (bundle / "Info.plist").open("rb") as f:
        return plistlib.load(f)
main = info(app)
extensions = list((app / "PlugIns").glob("*.appex"))
tunnels = [p for p in extensions if info(p).get("NSExtension", {}).get(
    "NSExtensionPointIdentifier") == "com.apple.networkextension.packet-tunnel"]
if len(tunnels) != 1:
    raise SystemExit(f"Expected one packet tunnel; inspect upstream layout: {tunnels}")
# Remove only the embedded VPN provider from the test IPA.
# The upstream app has a documented option to reuse an external VPN.
# Other extensions, Swift/Rust binaries and Skydive code are unchanged.
removed_id = info(tunnels[0])["CFBundleIdentifier"]
shutil.rmtree(tunnels[0])
report = {
    "app": main["CFBundleIdentifier"],
    "minimum_ios": main.get("MinimumOSVersion"),
    "executable": main["CFBundleExecutable"],
    "removed_tunnel": removed_id,
    "retained_extensions": [info(p)["CFBundleIdentifier"] for p in extensions if p not in tunnels],
    "status": "Unsigned experimental build; SideStore signing and device behavior unverified"
}
print(json.dumps(report, indent=2))
(out / "package-report.json").write_text(json.dumps(report, indent=2) + "\n")
(out / "app-path.txt").write_text(str(app))
(out / "executable.txt").write_text(main["CFBundleExecutable"])
if tuple(map(int, (main.get("MinimumOSVersion", "999") + ".0.0").split(".")[:3])) > (27, 0, 1):
    print("WARNING: minimum iOS may exceed user's iOS 27.0.1")
PY
APP="$(cat "$OUT/app-path.txt")"
EXE="$(cat "$OUT/executable.txt")"
lipo -verify_arch arm64 "$APP/$EXE"
# Check that this is an iPhoneOS app, not a simulator build.
xcrun vtool -show-build "$APP/$EXE" | tee "$OUT/macho-platform.txt"
grep -Eq 'platform IOS([[:space:]]|$)' "$OUT/macho-platform.txt"
rm "$OUT/app-path.txt" "$OUT/executable.txt"
# iOS will require SideStore to re-sign the main app and retained
# extensions. Do not attempt to manufacture a provisioning profile.
(cd "$STAGE" && zip -qry "$OUT/MobileDive-ExternalVPN-UNSIGNED.ipa" Payload)
unzip -tq "$OUT/MobileDive-ExternalVPN-UNSIGNED.ipa"
cp "$RUNNER_TEMP/md-audit/entitlements.json" "$OUT/"
git rev-parse HEAD > "$OUT/source-commit.txt"
cp "$RUNNER_TEMP/external-vpn.patch" "$OUT/"
(cd "$OUT" && shasum -a 256 *.ipa > SHA256SUMS.txt)

echo "Completed: $output/MobileDive-ExternalVPN-UNSIGNED.ipa"
echo "This is unsigned. Re-sign with your sideloader; VPN/device compatibility is untested."
echo "Build workspace retained at: $work"
