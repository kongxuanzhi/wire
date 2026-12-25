@echo off
chcp 65001 >nul
cd /d "%~dp0"
where python >nul 2>nul
if errorlevel 1 (
  echo 未找到 python，请先安装 Python 3.9+ 并勾选 Add to PATH
  exit /b 1
)
python -c "import tkinter, qrcode, Crypto, PIL" >nul 2>nul
if errorlevel 1 (
  echo 首次运行，正在安装依赖...
  python -m pip install --no-index --find-links=.\wheels -r requirements.txt
  if errorlevel 1 (
    echo 离线安装失败，请确认 wheels\ 是否有匹配本机 Python 版本的 whl，或联网执行 pip install -r requirements.txt
    exit /b 1
  )
)
python main.py %*
