#!/usr/bin/env bash
# Build, Developer ID codesign, Apple-notarize, GPG-sign, tag, and upload a macOS release to GitHub.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST_DIR="$REPO_DIR/dist"

usage() {
  cat <<'USAGE'
Usage: ./scripts/release-local.sh <version|tag> [options]

Examples:
  ./scripts/release-local.sh 1.0.1
  ./scripts/release-local.sh v1.0.0 --overwrite
  ./scripts/release-local.sh v1.0.0 --overwrite --skip-build

Options:
  --notary-profile <profile>   notarytool Keychain profile (default: $NOTARY_KEYCHAIN_PROFILE or ThermalCtlNotary)
  --overwrite                  Force-update an existing git tag and clobber existing GitHub release assets
  --skip-build                 Reuse existing notarized artifacts in dist/ (still verifies before upload)
  --skip-gpg                   Skip GPG signing/verification of SHA256SUMS.txt
  --title <title>              GitHub release title (default: "ThermalCtl v<version>")
  --draft                      Create new GitHub release as a draft
  -h, --help                   Show this help
USAGE
}

if [ $# -lt 1 ] || [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
  usage
  exit 0
fi

RAW_VERSION="$1"
shift
VERSION="${RAW_VERSION#v}"
TAG="v${VERSION}"
TITLE="ThermalCtl ${TAG}"
NOTARY_PROFILE="${NOTARY_KEYCHAIN_PROFILE:-ThermalCtlNotary}"
OVERWRITE=false
SKIP_BUILD=false
SKIP_GPG=false
DRAFT=false

while [ $# -gt 0 ]; do
  case "$1" in
    --notary-profile)
      if [ $# -lt 2 ]; then
        echo "Error: --notary-profile requires a value" >&2
        exit 1
      fi
      NOTARY_PROFILE="$2"
      shift
      ;;
    --notary-profile=*)
      NOTARY_PROFILE="${1#*=}"
      ;;
    --overwrite)
      OVERWRITE=true
      ;;
    --skip-build)
      SKIP_BUILD=true
      ;;
    --skip-gpg)
      SKIP_GPG=true
      ;;
    --title)
      if [ $# -lt 2 ]; then
        echo "Error: --title requires a value" >&2
        exit 1
      fi
      TITLE="$2"
      shift
      ;;
    --title=*)
      TITLE="${1#*=}"
      ;;
    --draft)
      DRAFT=true
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
  shift
done

if [ -z "$VERSION" ]; then
  echo "Error: Version must not be empty." >&2
  exit 1
fi

command -v gh >/dev/null 2>&1 || { echo "Error: GitHub CLI (gh) is required." >&2; exit 1; }
gh auth status >/dev/null

cd "$REPO_DIR"
if [ -n "$(git status --porcelain)" ]; then
  echo "Error: Git working tree is not clean. Commit or stash changes before releasing." >&2
  git status -s >&2
  exit 1
fi

DMG_FILE="$DIST_DIR/ThermalCtl-${VERSION}-mac-universal.dmg"
PKG_FILE="$DIST_DIR/ThermalCtl-${VERSION}-mac-universal.pkg"
SUMS_FILE="$DIST_DIR/SHA256SUMS.txt"
SIG_FILE="$DIST_DIR/SHA256SUMS.txt.asc"
KEYS_FILE="$DIST_DIR/KEYS.asc"

if [ "$SKIP_BUILD" = false ]; then
  BUILD_ARGS=(--release --notarize)
  if [ -n "$NOTARY_PROFILE" ]; then
    BUILD_ARGS=(--release --notary-profile "$NOTARY_PROFILE")
  fi
  VERSION="$VERSION" "$SCRIPT_DIR/build-app.sh" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}

  if [ "$SKIP_GPG" = false ]; then
    "$SCRIPT_DIR/sign-gpg.sh" "$DIST_DIR"
  fi
fi

echo "==> Verifying notarization, Gatekeeper assessment, and checksums for ${TAG}..."
for required in "$DMG_FILE" "$PKG_FILE" "$SUMS_FILE"; do
  if [ ! -f "$required" ]; then
    echo "Error: Missing release artifact: $required" >&2
    exit 1
  fi
done

xcrun stapler validate "$DMG_FILE"
xcrun stapler validate "$PKG_FILE"
spctl -a -vvv -t open --context context:primary-signature "$DMG_FILE"
spctl -a -vvv -t install "$PKG_FILE"
(cd "$DIST_DIR" && shasum -a 256 -c "$(basename "$SUMS_FILE")")

ASSETS=("$DMG_FILE" "$PKG_FILE" "$SUMS_FILE")
if [ "$SKIP_GPG" = false ]; then
  for required in "$SIG_FILE" "$KEYS_FILE"; do
    if [ ! -f "$required" ]; then
      echo "Error: Missing GPG release artifact: $required" >&2
      exit 1
    fi
  done
  gpg --batch --verify "$SIG_FILE" "$SUMS_FILE"
  ASSETS+=("$SIG_FILE" "$KEYS_FILE")
fi

if [ "$OVERWRITE" != true ]; then
  if git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null; then
    echo "Error: Tag ${TAG} already exists. Pass --overwrite to move it." >&2
    exit 1
  fi
  if gh release view "$TAG" >/dev/null 2>&1; then
    echo "Error: GitHub release ${TAG} already exists. Pass --overwrite to replace its assets." >&2
    exit 1
  fi
fi

echo "==> Pushing branch and tagging ${TAG}..."
git push origin HEAD
if [ "$OVERWRITE" = true ]; then
  git tag -f "$TAG"
  git push -f origin "$TAG"
else
  git tag "$TAG"
  git push origin "$TAG"
fi

if gh release view "$TAG" >/dev/null 2>&1; then
  echo "==> Updating existing GitHub release ${TAG} assets..."
  gh release upload "$TAG" --clobber "${ASSETS[@]}"
else
  echo "==> Creating GitHub release ${TAG}..."
  CREATE_ARGS=(--title "$TITLE" --generate-notes)
  if [ "$DRAFT" = true ]; then
    CREATE_ARGS+=(--draft)
  fi
  gh release create "$TAG" "${ASSETS[@]}" ${CREATE_ARGS[@]+"${CREATE_ARGS[@]}"}
fi

gh release view "$TAG" --json tagName,url,assets --jq '{tagName, url, assets: [.assets[].name]}'
