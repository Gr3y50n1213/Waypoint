#!/usr/bin/env bash
# Builds the storage node kit for a Windows computer: one folder, and a zip of it, to give to
# someone who will hold locked pieces of a server's backup (docs/storage-node.md).
#
#   deploy/storage/windows/make-kit.sh <folder to put it in>      (Git Bash, Rust with MSVC)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
out=${1:?usage: make-kit.sh <folder to put it in>}
target=x86_64-pc-windows-msvc
kit="$out/waypoint-storage-node"
[ ! -e "$kit" ] || { echo "STOP: $kit is already there; pick another folder" >&2; exit 1; }
cd "$root"

# The C runtime goes inside the program, so it runs on a computer with nothing else installed.
# Paths of the build computer are kept out of the program.
home=$(cygpath -m "${CARGO_HOME:-$HOME/.cargo}")
RUSTFLAGS="-C target-feature=+crt-static --remap-path-prefix=$home=cargo --remap-path-prefix=$(cygpath -m "$root")=waypoint" \
  cargo build --locked --release -p waypoint-server --target "$target"

mkdir -p "$kit"
cp "target/$target/release/waypoint-server.exe" "$here/start-node.cmd" "$here/show-id.cmd" \
  "$here/README.txt" deploy/storage/node.env.example "$kit/"
# It goes to other people: refuse to hand out one that names the user of the build computer.
me=${USERNAME:-$(id -un)}
if grep -aqiE "(Users|home)[\/]+$me" "$kit/waypoint-server.exe"; then
  echo "STOP: the program holds this computer's user folder; it is not for handing out" >&2
  exit 1
fi
cp LICENSE "$kit/LICENSE.txt"
cat > "$kit/SOURCE.txt" <<'TEXT'
The source code of this program: https://github.com/Gr3y50n1213/Waypoint
Build it yourself with deploy/storage/windows/make-kit.sh.
TEXT
node "$here/third-party.js" "$target" > "$kit/THIRD-PARTY.txt"
# Windows line ends, so Notepad and cmd read the text files as meant.
for f in "$kit"/*.cmd "$kit"/*.txt "$kit"/node.env.example; do
  sed -i 's/\r$//; s/$/\r/' "$f"
done
(cd "$out" && powershell -NoProfile -Command \
  "Compress-Archive -Path 'waypoint-storage-node' -DestinationPath 'waypoint-storage-node.zip' -Force")
echo "Kit: $kit"
echo "Zip: $out/waypoint-storage-node.zip"
sha256sum "$out/waypoint-storage-node.zip"
