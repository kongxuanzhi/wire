#!/bin/bash
# 离线安装依赖（无外网服务器）：需要 wheels/ 目录里有对应本机 Python/平台的 whl
# 用法：bash install_offline.sh [python3 路径]
set -e
cd "$(dirname "$0")"
PY="${1:-python3}"
if [ ! -d wheels ] || [ -z "$(ls wheels/*.whl 2>/dev/null)" ]; then
  echo "wheels/ 为空。请先在联网机器执行 bash download_wheels.sh 生成对应平台的 whl，再拷贝整个 sendcore/ 过去。"
  exit 1
fi
"$PY" -m pip install --no-index --find-links=./wheels -r requirements.txt
echo "依赖安装完成。运行：bash run.sh"
