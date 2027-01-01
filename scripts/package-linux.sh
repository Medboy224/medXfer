#!/usr/bin/env bash
# Builds medXfer's Linux package (WP-B.6 of the J6b plan): the app's bundle in a tar.gz, with
# DEPENDANCES.txt, the system libraries it needs and, on Debian and Ubuntu, their packages
# (G2A-08: the package runs outside the build tree; the fresh distribution test is in the CI).
# Usage (from the repository root): bash scripts/package-linux.sh [out_dir]
# Prerequisites: those of scripts/build-lib.sh (Go, gcc), Flutter, the GTK 3 development files.
# The package needs the glibc of the system it is built on, or a newer one: the CI builds it on
# Ubuntu 22.04.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
out=${1:-"$root/dist"}
version=$(sed -n 's/^version:[[:space:]]*\([^+[:space:]]*\).*/\1/p' "$root/app/pubspec.yaml")

# MEDXFER_SKIP_BUILD=1: the bundle is already built.
if [ "${MEDXFER_SKIP_BUILD:-}" != 1 ]; then
  bash "$root/scripts/build-lib.sh"
  bash "$root/scripts/stage-app-native.sh"
  # The Dart packages of pubspec.lock, and no other version (lot C of the audit, H-21).
  (cd "$root/app" && flutter pub get --enforce-lockfile && flutter build linux --release)
fi

bundle="$root/app/build/linux/x64/release/bundle"
for f in medxfer lib/libmedxfer.so lib/libflutter_linux_gtk.so data/icudtl.dat; do
  [ -e "$bundle/$f" ] || { echo "missing in the package: $f" >&2; exit 1; }
done

name="medxfer-$version-linux-x64"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -a "$bundle" "$stage/$name"

# The system libraries: what the program and its libraries need, outside the bundle.
deps="$stage/$name/DEPENDANCES.txt"
{
  echo "medXfer $version pour Linux x64 : bibliothèques du système nécessaires."
  glibc=$(find "$stage/$name" -type f \( -name medxfer -o -name '*.so' \) -exec objdump -T {} + 2>/dev/null |
    grep -o 'GLIBC_[0-9.]*' | sort -uV | tail -1)
  echo "glibc ${glibc#GLIBC_} ou plus récente."
  echo
  echo "Bibliothèques :"
  find "$stage/$name" -type f \( -name medxfer -o -name '*.so' \) -exec ldd {} + 2>/dev/null |
    awk '/=>/ && $3 ~ /^\// {print $3}' | grep -v "/$name/" |
    # The bundle's own libraries, even when a plugin finds them in the build tree.
    grep -v -F -f <(ls "$stage/$name/lib" | sed 's|^|/|') | sort -u > "$stage/libs"
  sed 's/^/  /' "$stage/libs"
  # OpenGL: libepoxy opens it while the app runs, so ldd does not see it. Without it the app
  # stops at once ("Couldn't open libEGL.so.1"), found on a fresh Ubuntu by the CI.
  echo "  libEGL.so.1, libGL.so.1, libGLESv2.so.2 et un pilote OpenGL : chargés au lancement"
  if command -v dpkg >/dev/null; then
    echo
    echo "Paquets Debian et Ubuntu (apt install) :"
    {
      # dpkg knows the real path: /lib is often a link to /usr/lib.
      while read -r lib; do
        dpkg -S "$(readlink -f "$lib")" 2>/dev/null || dpkg -S "$lib" 2>/dev/null || echo "no package owns $lib" >&2
      done < "$stage/libs" | cut -d: -f1
      # The OpenGL loaded at launch, and Mesa's drivers (software rendering without a GPU).
      printf '%s\n' libegl1 libgl1 libgles2 libgl1-mesa-dri
    } | sort -u > "$stage/pkgs"
    sed 's/^/  /' "$stage/pkgs"
  fi
  # Videos and songs (WP-8.2b, D8): the system's libmpv, never in the package. Not among the
  # packages above: medXfer starts without it (app/linux/mpv_relay), which the fresh test checks.
  echo
  echo "Facultatif, pour lire les vidéos et la musique : la libmpv du système"
  echo "  (apt install libmpv2 ; libmpv1 sur Ubuntu 22.04 et Zorin 17). Sans elle, medXfer"
  echo "  démarre et ouvre les images ; les vidéos et la musique disent quoi installer."
} > "$deps"

mkdir -p "$out"
# Owned by root in the archive: unpacked by root, the files would keep the builder's user, and
# another user of the system with that number could change the app (lot C of the audit, M-26).
tar --owner=0 --group=0 --numeric-owner -C "$stage" -czf "$out/$name.tar.gz" "$name"
ls -l "$out/$name.tar.gz"
sha256sum "$out/$name.tar.gz"
cat "$deps"

# Debian / Ubuntu / Zorin .deb package (plan J8, WP-8.8, decision D5): installs under /opt/medxfer
# with desktop launcher, V4 icons, and Recommends on system libmpv (decision D8).
if command -v dpkg-deb >/dev/null && [ -s "$stage/pkgs" ]; then
  deb_root="$stage/deb"
  mkdir -p "$deb_root/DEBIAN" "$deb_root/opt" "$deb_root/usr/bin" \
    "$deb_root/usr/share/applications" \
    "$deb_root/usr/share/icons/hicolor/256x256/apps" \
    "$deb_root/usr/share/icons/hicolor/scalable/apps"
  cp -a "$bundle" "$deb_root/opt/medxfer"
  ln -s /opt/medxfer/medxfer "$deb_root/usr/bin/medxfer"
  install -m 644 "$root/packaging/linux/com.exansial.medxfer.desktop" \
    "$deb_root/usr/share/applications/com.exansial.medxfer.desktop"
  install -m 644 "$root/app/assets/icon/medxfer-icon-256.png" \
    "$deb_root/usr/share/icons/hicolor/256x256/apps/com.exansial.medxfer.png"
  install -m 644 "$root/app/assets/icon/medxfer-icon.svg" \
    "$deb_root/usr/share/icons/hicolor/scalable/apps/com.exansial.medxfer.svg"
  installed_kb=$(du -sk "$deb_root/opt" "$deb_root/usr" | awk '{s += $1} END {print s}')
  deb_depends=$(awk 'NR > 1 { printf ", " } { printf "%s", $0 }' "$stage/pkgs")
  cat > "$deb_root/DEBIAN/control" <<EOF
Package: medxfer
Version: $version
Section: net
Priority: optional
Architecture: amd64
Maintainer: Exansial <Medboy224@users.noreply.github.com>
Homepage: https://github.com/Medboy224/medXfer
Installed-Size: $installed_kb
Depends: $deb_depends
Recommends: libmpv2 | libmpv1
Description: Encrypted peer-to-peer local file transfer
 medXfer transfers files directly between devices on the same local network
 with mutual TLS 1.3 encryption and no server.
EOF
  chmod 755 "$deb_root/DEBIAN"
  chmod 644 "$deb_root/DEBIAN/control"
  dpkg-deb --root-owner-group --build "$deb_root" "$out/$name.deb"
  ls -l "$out/$name.deb"
  sha256sum "$out/$name.deb"
fi
