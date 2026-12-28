#!/bin/sh
# Makes the files behind the memory's search by meaning. Only needed to change the model; the results are in Resources/Memory.
# Pinned to one version of the model, and checked, so the same files come out every time.
set -eu
cd "$(dirname "$0")/../.."
FROM="https://huggingface.co/minishlab/potion-base-8M/resolve/bf8b056651a2c21b8d2565580b8569da283cab23"
SUM="f65d0f325faadc1e121c319e2faa41170d3fa07d8c89abd48ca5358d9a223de2"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
curl -fsSL -o "$WORK/model.safetensors" "$FROM/model.safetensors"
curl -fsSL -o "$WORK/tokenizer.json" "$FROM/tokenizer.json"
echo "$SUM  $WORK/model.safetensors" | shasum -a 256 -c -
mkdir -p Resources/Memory
swiftc -O scripts/meaning/convert.swift -o "$WORK/convert"
"$WORK/convert" "$WORK" Resources/Memory
