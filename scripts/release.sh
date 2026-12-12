#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: ./scripts/release.sh <version> [--push]"
  echo "Example: ./scripts/release.sh 1.4.1 --push"
  exit 1
fi

RAW_VERSION="$1"
VERSION="${RAW_VERSION#v}"
TAG="v${VERSION}"
SHOULD_PUSH=0
if [[ "${2:-}" == "--push" ]]; then
  SHOULD_PUSH=1
fi

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "Error: version '$RAW_VERSION' must follow semantic versioning (e.g. 1.4.1)." >&2
  exit 1
fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -n "$(git status --porcelain)" ]]; then
  echo "Error: working tree has uncommitted changes. Commit or stash them first." >&2
  exit 1
fi

if git rev-parse "$TAG" >/dev/null 2>&1; then
  echo "Error: tag '$TAG' already exists." >&2
  exit 1
fi

echo "Stamping version $VERSION in ReleaseUpdater.swift..."
/usr/bin/sed -i '' "s/public static let fallbackVersion = \".*\"/public static let fallbackVersion = \"${VERSION}\"/" Sources/MevoCoreKit/ReleaseUpdater.swift

echo "Running swift test..."
swift test

git add Sources/MevoCoreKit/ReleaseUpdater.swift
if ! git diff --cached --quiet; then
  git commit -m "Release ${TAG}"
fi
git tag -a "$TAG" -m "Mevo Core Control ${TAG}"

echo ""
echo "Created tag ${TAG}."
if [[ "$SHOULD_PUSH" -eq 1 ]]; then
  echo "Pushing main and ${TAG} to origin..."
  git push origin main
  git push origin "$TAG"
  echo "GitHub Actions release workflow triggered!"
else
  echo "Push to trigger the GitHub Release workflow:"
  echo "  git push origin main && git push origin ${TAG}"
fi
