#!/bin/sh
# Builds .build/voices/spaceleap-zonos, the helper that speaks Indian languages, from fixed versions of its sources. Only when something has changed.
# Needs git and Apple's Command Line Tools. CMake and Ninja are fetched into .build if they aren't installed.
set -eu
cd "$(dirname "$0")/.."
SOURCE="9d9dfaae33f8b8303f22966e7b047fb976f261b2"
GGML="a05c9922613c6a2230dbb1d0de679519ecafb4f0"
STORE="$PWD/.build/voices"
MARK="$SOURCE $(cat Engines/zonos/* | shasum -a 256 | cut -c1-64)"
if [ -x "$STORE/spaceleap-zonos" ] && [ "$(cat "$STORE/mark" 2>/dev/null)" = "$MARK" ]; then exit 0; fi
mkdir -p "$STORE"
if [ "$(git -C "$STORE/source" rev-parse HEAD 2>/dev/null)" != "$SOURCE" ]; then
    rm -rf "$STORE/source" "$STORE/build"
    git init -q "$STORE/source"
    git -C "$STORE/source" fetch -q --depth 1 https://github.com/Zyphra/ZONOS3-Mini "$SOURCE"
    git -C "$STORE/source" checkout -q FETCH_HEAD
    git -C "$STORE/source" submodule update -q --init --depth 1 servers/ggml/ggml
    [ "$(git -C "$STORE/source/servers/ggml/ggml" rev-parse HEAD)" = "$GGML" ]
    for PATCH in "$STORE"/source/servers/ggml/patches/*.patch; do git -C "$STORE/source/servers/ggml/ggml" apply "$PATCH"; done
fi
TOOLS="$STORE/tools/bin"
if ! command -v cmake >/dev/null || ! command -v ninja >/dev/null; then
    if [ ! -x "$TOOLS/ninja" ]; then
        python3 -m venv "$STORE/tools"
        "$TOOLS/pip" install -q --disable-pip-version-check cmake==3.31.6 ninja==1.11.1.4
    fi
    PATH="$TOOLS:$PATH"
fi
cmake -S Engines/zonos -B "$STORE/build" -G Ninja -DZONOS_SOURCE="$STORE/source" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 >"$STORE/log" 2>&1 || { tail -20 "$STORE/log" >&2; exit 1; }
ninja -C "$STORE/build" spaceleap-zonos >>"$STORE/log" 2>&1 || { tail -20 "$STORE/log" >&2; exit 1; }
strip -x -o "$STORE/spaceleap-zonos" "$STORE/build/spaceleap-zonos"
echo "$MARK" >"$STORE/mark"
