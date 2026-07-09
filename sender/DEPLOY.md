# 发送端离线部署说明（隔离服务器）

PC/服务器发送端为纯终端程序，**运行时不请求任何网络**。仅安装阶段需要依赖包，
在隔离机上通过预下载的 whl 离线安装。

## 依赖
- Python 3.7+
- `qrcode`（生成二维码矩阵）
- `pycryptodome`（AES-256-CBC 加解密）

## 步骤一：在有网机器下载离线 whl
```bash
mkdir wheels
pip download qrcode pycryptodome -d ./wheels
# 将整个 wheels/ 目录与 qr_sender.py 一起拷贝到隔离服务器
```

## 步骤二：在隔离服务器离线安装
```bash
pip install --no-index --find-links=./wheels qrcode pycryptodome
```

## 步骤三：配置并运行
编辑 `qr_sender.py` 顶部参数（与 iPhone 端保持完全一致）：
- `KEY`：32 字节字符串
- `IV`：16 字节字符串
- `SRC_FOLDER`：待传输文件夹绝对路径
- `CHUNK_SIZE`：分片字节（默认 600，越小二维码越易识别）
- `SCAN_DELAY`：二维码切换间隔秒数（默认 0.35）

运行：
```bash
python3 qr_sender.py
```
程序会先内存打包 tar.gz、分片加密、预生成全部二维码，随后无限轮播。
`Ctrl+C` 优雅退出。

## 提示
- 终端建议使用等宽字体、深色背景、字号调小，使整张二维码完整显示不换行。
- 若二维码超出屏幕换行会导致无法识别：减小 `CHUNK_SIZE` 或缩小终端字号。
