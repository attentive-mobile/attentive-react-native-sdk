#!/usr/bin/env bash
# Builds a stock React Native app at the given version against the packed SDK:
# typecheck, Metro bundle, then a native Debug build for one platform.
#
# Usage: scripts/compat-build.sh <rn-version> <android|ios>
#   rn-version       0.77 (latest patch of that minor), 0.77.3, or latest
#   SDK_TARBALL      packed SDK to install; defaults to `npm pack` of this checkout
#   COMPAT_WORK_DIR  where the app is generated and kept; defaults to a temp dir
#                    that is removed on exit
set -euo pipefail

usage() {
  echo "Usage: $0 <rn-version: 0.77 | 0.77.3 | latest> <android|ios>" >&2
  exit 2
}

[ $# -eq 2 ] || usage
RN_INPUT=$1
PLATFORM=$2
case "$PLATFORM" in
  android | ios) ;;
  *) usage ;;
esac

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PACKAGE='@attentive-mobile/attentive-react-native-sdk'
APP_NAME=CompatApp
RN_CLI_VERSION=${COMPAT_RN_CLI_VERSION:-21.0.0}

if [ -n "${COMPAT_WORK_DIR:-}" ]; then
  mkdir -p "$COMPAT_WORK_DIR"
  WORK_DIR=$(cd "$COMPAT_WORK_DIR" && pwd)
else
  WORK_DIR=$(mktemp -d)
  trap 'rm -rf "$WORK_DIR"' EXIT
fi

step() { printf '\n=== %s ===\n' "$*"; }

# React Native 0.77 pins fmt 11.0.2, which fails Xcode 26's consteval checks when built as
# C++20. An app on that version can't build without this Podfile patch, with or without
# the SDK, so the stock app gets it too. It does nothing for other fmt versions.
patch_podfile_for_fmt() {
  ruby -e '
    path = ARGV[0]
    lines = File.readlines(path)
    start = lines.index { |l| l.include?("react_native_post_install(") }
    close = start && (start...lines.size).find { |i| lines[i] =~ /^\s*\)\s*$/ }
    abort("react_native_post_install call not found in #{path}") unless close
    lines.insert(close + 1, <<~RUBY)
      fmt = installer.pod_targets.find { |t| t.name == "fmt" }
      if fmt && fmt.root_spec.version.to_s == "11.0.2"
        installer.pods_project.targets.each do |target|
          next unless target.name == "fmt"
          target.build_configurations.each do |config|
            config.build_settings["CLANG_CXX_LANGUAGE_STANDARD"] = "c++17"
          end
        end
      end
    RUBY
    File.write(path, lines.join)
  ' Podfile
}

case "$RN_INPUT" in
  latest) RN_VERSION=$(npm view react-native@latest version) ;;
  *.*.*) RN_VERSION=$RN_INPUT ;;
  *.*)
    RN_VERSION=$(npm view "react-native@~${RN_INPUT}.0" version --json | node -e '
      const out = require("fs").readFileSync(0, "utf8").trim()
      if (!out) process.exit(0)
      const versions = [].concat(JSON.parse(out))
      versions.sort((a, b) => a.split(".")[2] - b.split(".")[2])
      console.log(versions.pop())
    ')
    ;;
  *) usage ;;
esac
if [ -z "$RN_VERSION" ]; then
  echo "No react-native release matches '$RN_INPUT'" >&2
  exit 1
fi

if [ -n "${SDK_TARBALL:-}" ]; then
  if [ ! -f "$SDK_TARBALL" ]; then
    echo "SDK_TARBALL not found: $SDK_TARBALL" >&2
    exit 1
  fi
  TARBALL=$(cd "$(dirname "$SDK_TARBALL")" && pwd)/$(basename "$SDK_TARBALL")
else
  step "Pack the SDK"
  rm -rf "$WORK_DIR/pack"
  mkdir -p "$WORK_DIR/pack"
  (cd "$REPO_ROOT" && npm pack --pack-destination "$WORK_DIR/pack")
  TARBALL=$(ls "$WORK_DIR"/pack/*.tgz)
fi

step "Create a React Native $RN_VERSION app"
echo "node $(node -v), npm $(npm -v)"
rm -rf "${WORK_DIR:?}/$APP_NAME"
cd "$WORK_DIR"
npx -y "@react-native-community/cli@$RN_CLI_VERSION" init "$APP_NAME" --version "$RN_VERSION" \
  --skip-install --skip-git-init --install-pods false --pm npm </dev/null
cd "$APP_NAME"

step "Install the SDK from $(basename "$TARBALL")"
npm install --no-audit --no-fund "$TARBALL"

# Import the SDK from the app so tsc and Metro have to resolve it.
{
  cat <<EOF
import {initialize, identify} from '$PACKAGE';

initialize({attentiveDomain: 'example', mode: 'production'});
identify({email: 'someone@example.com'});

EOF
  cat App.tsx
} >App.tsx.new
mv App.tsx.new App.tsx

step "Typecheck"
npx tsc --noEmit

step "Bundle for $PLATFORM"
mkdir -p "$WORK_DIR/out"
npx react-native bundle --platform "$PLATFORM" --dev false --entry-file index.js \
  --bundle-output "$WORK_DIR/out/index.$PLATFORM.bundle" --assets-dest "$WORK_DIR/out"

if [ "$PLATFORM" = android ]; then
  step "Build for Android"
  cd android
  ./gradlew :app:assembleDebug -PreactNativeArchitectures="${COMPAT_ANDROID_ABI:-arm64-v8a}"
else
  step "Install pods"
  cd ios
  patch_podfile_for_fmt
  # React Native fetches its prebuilt archives with a bare curl, so a stalled transfer
  # hangs until the server drops it. Give up on a stall after a minute and retry.
  export CURL_HOME="$WORK_DIR/curl"
  mkdir -p "$CURL_HOME"
  printf '%s\n' 'speed-limit = 100000' 'speed-time = 60' 'retry = 3' 'retry-all-errors' >"$CURL_HOME/.curlrc"
  pod install

  step "Build for iOS"
  xcodebuild -quiet -workspace "$APP_NAME.xcworkspace" -scheme "$APP_NAME" -configuration Debug \
    -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$WORK_DIR/DerivedData" \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO \
    build
fi

step "OK: React Native $RN_VERSION builds with the SDK on $PLATFORM"
