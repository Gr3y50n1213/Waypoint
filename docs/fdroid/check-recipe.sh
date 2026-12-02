#!/usr/bin/env bash
# Checks the F-Droid recipe with F-Droid's own tool (fdroidserver, a pinned release at least two
# weeks old): "fdroid lint" for the rules F-Droid's reviewers apply, and "fdroid rewritemeta" to see
# that the file is in the canonical form their automatic check demands. Needs Python 3 with venv.
#   docs/fdroid/check-recipe.sh
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
app=org.waypoint.waypoint_app
version=2.4.5
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

python3 -m venv "$work/venv"
"$work/venv/bin/pip" install --quiet "fdroidserver==$version"
fdroid="$work/venv/bin/fdroid"

mkdir -p "$work/fdroiddata/metadata"
cp "$here/$app.yml" "$work/fdroiddata/metadata/$app.yml"
cd "$work/fdroiddata"
printf 'sdk_path: %s\n' "$work/no-sdk" > config.yml
chmod 600 config.yml
# The list of categories F-Droid accepts is kept in its data repository, not in the tool. Fetched
# fresh, so the check follows their rules; if it cannot be fetched the check fails (it never passes
# on a guess).
mkdir -p config
curl -fsSL --max-time 60 -o config/categories.yml \
  https://gitlab.com/fdroid/fdroiddata/-/raw/master/config/categories.yml
# The file names a picture for some categories; only the names matter here, and the tool would
# otherwise look for the picture files next to it.
sed -i '/^[[:space:]]*icon:/d' config/categories.yml

echo "== fdroid lint"
"$fdroid" lint -v "$app"
echo "== fdroid rewritemeta (the file must already be in canonical form)"
"$fdroid" rewritemeta "$app"
if diff -u "$here/$app.yml" "metadata/$app.yml"; then
  echo "ok   the recipe is in canonical form"
else
  echo "FAIL rewritemeta would change the recipe (differences above); copy its form into docs/fdroid/"
  exit 1
fi
echo "ok   fdroid lint passed (fdroidserver $version)"
