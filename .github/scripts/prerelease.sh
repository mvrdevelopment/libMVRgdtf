#!/usr/bin/env bash
# Publishes the package in the current folder as a feature prerelease or a canary to GitHub Packages.
# Used by release-feature.yml and release-canary.yml. Never commits to any branch.
#
#   KIND=feature PREID=<name>  -> <next>-<name>.<n>, dist-tag <name>, git tag v<version> + GitHub prerelease
#   KIND=canary                -> <next>-canary.<run number>, dist-tag canary, no git tag, no GitHub release
#
# <next> = patch after the current "latest" dist-tag (e.g. latest 9.0.17 -> 9.0.18).
# Environment: KIND, PREID (feature only), DRY_RUN (true|false), RUN_NUMBER (canary only),
#              NODE_AUTH_TOKEN (npm), GH_TOKEN (gh, feature only), GITHUB_STEP_SUMMARY, GITHUB_OUTPUT.
set -euo pipefail

NAME=$(node -p "require('./package.json').name")

case "$KIND" in
  feature)
    if ! [[ "${PREID:-}" =~ ^[a-z][a-z0-9-]*$ ]]; then
      echo "::error::preid must match ^[a-z][a-z0-9-]*\$ (got '${PREID:-}')"
      exit 1
    fi
    case "$PREID" in
      latest|next|beta|alpha|canary)
        echo "::error::preid '$PREID' is reserved (latest, next, beta, alpha, canary)"
        exit 1 ;;
    esac
    TAG="$PREID" ;;
  canary)
    if ! [[ "${RUN_NUMBER:-}" =~ ^[0-9]+$ ]]; then
      echo "::error::RUN_NUMBER is missing"
      exit 1
    fi
    TAG="canary" ;;
  *)
    echo "::error::KIND must be feature or canary (got '$KIND')"
    exit 1 ;;
esac

LATEST=$(npm view "$NAME" dist-tags.latest 2>/dev/null || true)
if [ -z "$LATEST" ]; then
  echo "::error::Could not read the 'latest' dist-tag of $NAME"
  exit 1
fi
PUBLISHED=$(npm view "$NAME" versions --json 2>/dev/null || echo "[]")

VERSION=$(LATEST="$LATEST" PUBLISHED="$PUBLISHED" KIND="$KIND" PREID="${PREID:-}" RUN_NUMBER="${RUN_NUMBER:-}" node -e '
  const m = /^(\d+)\.(\d+)\.(\d+)$/.exec(process.env.LATEST);
  if (!m) { console.error(`::error::latest dist-tag is not a stable version: ${process.env.LATEST}`); process.exit(1); }
  const next = `${m[1]}.${m[2]}.${Number(m[3]) + 1}`;
  let published = JSON.parse(process.env.PUBLISHED || "[]");
  if (!Array.isArray(published)) published = [published];
  const taken = new Set(published);
  let version;
  if (process.env.KIND === "feature") {
    const prefix = `${next}-${process.env.PREID}.`;
    const numbers = published
      .filter((v) => v.startsWith(prefix) && /^\d+$/.test(v.slice(prefix.length)))
      .map((v) => Number(v.slice(prefix.length)));
    version = prefix + (numbers.length ? Math.max(...numbers) + 1 : 0);
  } else {
    const base = `${next}-canary.${process.env.RUN_NUMBER}`;
    version = base;
    for (let i = 1; taken.has(version); i++) version = `${base}.${i}`;
  }
  console.log(version);
')

if [ "$KIND" = "feature" ] && git ls-remote --exit-code --tags origin "refs/tags/v$VERSION" >/dev/null 2>&1; then
  echo "::error::git tag v$VERSION already exists"
  exit 1
fi

COMMIT=$(git rev-parse HEAD)
echo "Package:  $NAME"
echo "Latest:   $LATEST"
echo "Version:  $VERSION"
echo "Dist-tag: $TAG"
echo "Commit:   $COMMIT"
echo "version=$VERSION" >> "$GITHUB_OUTPUT"
echo "dist_tag=$TAG" >> "$GITHUB_OUTPUT"

npm version "$VERSION" --no-git-tag-version --allow-same-version

if [ "$DRY_RUN" = "true" ]; then
  npm publish --dry-run --tag "$TAG"
  VERB="Would publish"
else
  npm publish --tag "$TAG"
  VERB="Published"
  if [ "$KIND" = "feature" ]; then
    git tag -a "v$VERSION" -m "v$VERSION" "$COMMIT"
    git push origin "refs/tags/v$VERSION"
    gh release create "v$VERSION" --prerelease --verify-tag --title "v$VERSION" \
      --notes "Feature prerelease \`$NAME@$VERSION\` (dist-tag \`$TAG\`) from commit $COMMIT."
  fi
fi

{
  echo "### $VERB \`$NAME@$VERSION\`"
  echo ""
  echo "| | |"
  echo "|---|---|"
  echo "| Kind | $KIND |"
  echo "| Dist-tag | \`$TAG\` |"
  echo "| Based on latest | \`$LATEST\` |"
  echo "| Commit | \`$COMMIT\` |"
  echo "| Dry run | $DRY_RUN |"
  echo ""
  echo "Install: \`npm install $NAME@$VERSION\`"
} >> "$GITHUB_STEP_SUMMARY"
