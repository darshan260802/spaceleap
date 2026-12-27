#!/bin/zsh
# Compares ways of recognising simple requests without the main model. Not part of the app.
# Usage: scripts/tiny-model-eval/run.sh <work folder>   Downloads about 34 MB there on the first run. Needs uv.
set -euo pipefail
here=${0:A:h}; root=${here:h:h}
[[ $# == 1 ]] || { print "usage: run.sh <work folder>"; exit 1 }
mkdir -p $1/model; work=${1:A}

base=https://huggingface.co/minishlab/blink-8M/resolve/ba7762055430a762ddaa820f27ce1595a8832783
for file in tokenizer.json model.safetensors; do [[ -f $work/model/$file ]] || curl -fsSL -o $work/model/$file $base/$file; done
print "9fb42e7cbc2991e70d8b0e617d5cd51a6f8acbef733a1c7ef86b458917ea870c  $work/model/model.safetensors" | shasum -a 256 -c -
# CLINC150 (CC BY 3.0): requests to a voice assistant, none of them about tabs, scrolling or zooming.
[[ -f $work/clinc.json ]] || curl -fsSL -o $work/clinc.json https://raw.githubusercontent.com/clinc/oos-eval/master/data/data_full.json

names=(blink apple)   # "contextual" (Apple's larger model) also works: slower to run, and it scored worst.
python=(uv run --no-project --python 3.12 --with numpy --with scikit-learn python $here/compare.py $work $work/clinc.json $here/requests.txt)
$python texts
swiftc -O -swift-version 5 -enable-bare-slash-regex -suppress-warnings -o $work/embed $here/main.swift $root/Sources/AssistantCore/*.swift
# Vectors side by side, then timings one at a time so they don't disturb each other.
jobs=()
for name in $names; do $work/embed $work/model $work/texts.txt $work/$name.json $name & jobs+=($!); done
for job in $jobs; do wait $job; done
head -1000 $work/texts.txt > $work/some.txt
for name in $names; do $work/embed $work/model $work/some.txt $work/$name-time.json $name; done
$python ${(j:,:)names}
