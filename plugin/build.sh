#!/bin/sh
# 输出独立安装目录，只含原生入口和清单。
set -eu
cd "$(dirname "$0")"
cargo build --locked --release --target-dir target
mkdir -p target/package
cp plugin.json target/package/
cp target/release/plugin target/package/plugin
