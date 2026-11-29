#!/usr/bin/env bash
# Build a WebSocket-capable libcurl into vendor/curl.
#
# Ubuntu 24.04 ships libcurl 8.5.0 without WebSocket support. leanhttp loads
# libcurl at run time, and the bot's executables carry an rpath pointing at
# vendor/curl/lib, so this private copy is used instead of the system one.
# Nothing outside this repository is modified.
#
# Requires: gcc, make, gpg, libssl-dev.
set -euo pipefail

CURL_VERSION="${CURL_VERSION:-8.23.0}"
# Daniel Stenberg's release-signing key, as published on https://curl.se/download.html
CURL_KEY_FPR="27EDEAF22F3ABCEB50DB9A125CC908FDB71E12C2"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX="$ROOT/vendor/curl"
WORK="$ROOT/vendor/build"
TARBALL="curl-$CURL_VERSION.tar.xz"

mkdir -p "$WORK"
cd "$WORK"

echo "== downloading curl $CURL_VERSION (skipped if already present)"
[[ -f "$TARBALL" ]] || curl -fsSLO "https://curl.se/download/$TARBALL"
[[ -f "$TARBALL.asc" ]] || curl -fsSLO "https://curl.se/download/$TARBALL.asc"
[[ -f daniel-mykey.asc ]] || curl -fsSL -o daniel-mykey.asc https://daniel.haxx.se/mykey.asc

echo "== verifying the release signature (keyring kept in vendor/build/gnupg)"
mkdir -p gnupg && chmod 700 gnupg
gpg --homedir ./gnupg --quiet --import daniel-mykey.asc
if gpg --homedir ./gnupg --status-fd 1 --verify "$TARBALL.asc" "$TARBALL" 2>/dev/null \
    | grep -q "VALIDSIG $CURL_KEY_FPR"; then
  echo "signature OK: $CURL_KEY_FPR"
else
  echo "signature check FAILED for $TARBALL" >&2
  exit 1
fi

echo "== building"
rm -rf "curl-$CURL_VERSION"
tar -xf "$TARBALL"
cd "curl-$CURL_VERSION"

# WebSockets on; protocols the bot never uses off, which also avoids needing
# their development packages.
./configure --prefix="$PREFIX" \
  --with-openssl \
  --enable-websockets \
  --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt \
  --with-ca-path=/etc/ssl/certs \
  --without-libpsl --without-zlib --without-brotli --without-zstd \
  --without-libidn2 --without-nghttp2 --without-libssh --without-libssh2 \
  --disable-ldap --disable-ldaps --disable-rtsp --disable-dict \
  --disable-telnet --disable-tftp --disable-pop3 --disable-imap \
  --disable-smtp --disable-gopher --disable-mqtt --disable-smb \
  --disable-manual --disable-docs --disable-static

make -j"$(nproc)"
make install

echo "== result"
"$PREFIX/bin/curl" --version
if "$PREFIX/bin/curl" --version | grep -qw wss; then
  echo "libcurl with WebSocket support installed in $PREFIX/lib"
else
  echo "the built libcurl lacks wss support" >&2
  exit 1
fi
