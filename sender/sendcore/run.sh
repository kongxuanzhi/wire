#!/bin/bash
# 一键启动发送端（自动选 Python，自动装依赖，自动生成测试文件）
# 用法：bash run.sh [选项]        例：bash run.sh --src /path/to/folder
#       bash run.sh --self-check  无窗口自检
set -e
cd "$(dirname "$0")"

# 选一个可用的 python3（优先系统/用户环境的，其次 miniforge/miniconda）
PY=""
for cand in python3 "$HOME/miniforge3/bin/python3" "$HOME/miniconda3/bin/python3" /usr/local/bin/python3; do
  if command -v "$cand" >/dev/null 2>&1 || [ -x "$cand" ]; then
    if "$cand" -c "import tkinter, qrcode, Crypto, PIL" >/dev/null 2>&1; then
      PY="$cand"; break
    fi
  fi
done

if [ -z "$PY" ]; then
  # 没有装齐依赖的 Python → 尝试离线安装
  for cand in python3 "$HOME/miniforge3/bin/python3" "$HOME/miniconda3/bin/python3"; do
    if command -v "$cand" >/dev/null 2>&1 || [ -x "$cand" ]; then
      if "$cand" -c "import tkinter" >/dev/null 2>&1; then
        bash install_offline.sh "$cand"
        PY="$cand"; break
      fi
    fi
  done
fi

if [ -z "$PY" ]; then
  echo "未找到带 tkinter 的 Python。macOS 请安装 python.org 版 Python；Linux 请装 python3-tk。"
  exit 1
fi

exec "$PY" main.py "$@"
