#!/bin/bash
# 在联网机器下载「当前 Python 版本 + 当前操作系统」的离线 whl 到 wheels/
# 然后把整个 sendcore/ 目录拷到隔离服务器，在服务器上跑 install_offline.sh
# 用法：bash download_wheels.sh [python3 路径]
set -e
cd "$(dirname "$0")"
PY="${1:-python3}"
mkdir -p wheels
"$PY" -m pip download --only-binary=:all: -r requirements.txt -d ./wheels
echo "已下载到 wheels/："
ls -la wheels/*.whl
