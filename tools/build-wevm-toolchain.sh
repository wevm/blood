#!/bin/sh
# tools/build-wevm-toolchain.sh OUT_DIR - build this fork as an installable toolchain.
#
# The v0.0.29 release, or $BLOOD_SEED (an unpacked release folder), builds this checkout's compiler.
# That compiler then seals this checkout's std. OUT_DIR gets the archive and SHA256SUMS.txt that
# tools/install/install.sh takes, and the command that installs them is printed last.
#
# Needs clang and lld 16 or newer ($BLOOD_CC), curl, tar, and about 6 GB of memory at BLOOD_JOBS=3.
# `share/` and `blood-dev` come from the seed, since the fork changes neither. The migration rules come
# from this checkout, so that `blood rewrite --to` knows the version it builds.
set -eu
umask 022
die() { printf 'build-wevm-toolchain: %s\n' "$*" >&2; exit 1; }

[ $# -eq 1 ] || die "usage: tools/build-wevm-toolchain.sh OUT_DIR"
root=$(CDPATH='' cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1"
out=$(CDPATH='' cd "$1" && pwd)
seed_version=0.0.29
# The compiler's own version names the archive. It is ahead of the seed's while a release is prepared.
part() { sed -n "s/^pub const BLOOD_VERSION_$1: u16 = \([0-9]*\)u16\$/\1/p" "$root/compiler/ir/version.blood"; }
version=$(part MAJOR).$(part MINOR).$(part PATCH)

case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) host=linux-x86_64 sum=9b79537d6096747979ea1d63d92a14aacd4a041ab8e1b4c6e8e74329ab421083 ;;
    Linux-aarch64) host=linux-arm64 sum=7d89c373b932ae318c022644e7101fa9a2cd792ff293e76012c19abcc5b51025 ;;
    Darwin-arm64) host=macos-arm64 sum=f9d08c66232ecf20ac9b57653e9556fd1f21e956e72cae2ba7cf829e303e7e86 ;;
    *) die "no $seed_version release for $(uname -s) $(uname -m)" ;;
esac
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/blood-wevm.XXXXXX")
trap 'rm -rf "$work"' EXIT
trap 'exit 130' INT TERM

seed=${BLOOD_SEED:-}
if [ -z "$seed" ]; then
    seed=$work/seed
    mkdir "$seed"
    curl -fsSL -o "$work/seed.tar.gz" \
        "https://github.com/anomalyco/blood/releases/download/v$seed_version/blood-$seed_version-$host.tar.gz"
    [ "$(sha256 "$work/seed.tar.gz")" = "$sum" ] || die "the seed's sha256 does not match"
    tar -xzf "$work/seed.tar.gz" -C "$seed"
fi
seed=$(CDPATH='' cd "$seed" && pwd)

# Neither a sealed std nor a cached object from another compiler may reach this build.
export BLOOD_CACHE_DIR="$work/cache" BLOOD_JOBS="${BLOOD_JOBS:-3}" BLOOD_STD_STORE=0
unset BLOOD_DB BLOOD_OBJ_CACHE BLOOD_TOOLCHAIN BLOOD_CPU BLOOD_LTO 2>/dev/null || true

kit=$work/kit
mkdir "$kit"
sh "$root/tools/stage-bootstrap-ws.sh" "$work/src" "$root"
(cd "$work/src" && "$seed/blood" --db "$work/db" build blood.drive.main -o "$kit/blood")
(cd "$root" && "$kit/blood" --db "$work/std-db" build --std-store "$kit/std-store")
[ -s "$kit/std-store/sysroot.k2" ] || die "the std store holds no sysroot.k2"
cp -R "$seed/share" "$seed/blood-dev" "$kit/"
cp "$root"/releases/migrations/to-*.blood "$kit/share/migrations/"
cp "$root/LICENSE" "$root/THIRD-PARTY-NOTICES.md" "$root/UNICODE-LICENSE.txt" "$kit/"

case "$("$kit/blood" --version)" in
    *" $version "*) ;;
    *) die "the compiler does not report $version" ;;
esac
name=blood-$version-$host.tar.gz
tar -czf "$out/$name" -C "$kit" .
printf '%s  %s\n' "$(sha256 "$out/$name")" "$name" >"$out/SHA256SUMS.txt"

# The installer keeps a v$version it already has from the same repository, so remove that one first.
cat <<EOF
Install it in place of the $version release:
  rm -rf ~/.blood/toolchains/v$version
  sh $root/tools/install/install.sh --version $version --repo wevm/blood \\
    --archive $out/$name --checksums $out/SHA256SUMS.txt
EOF
