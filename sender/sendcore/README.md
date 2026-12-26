# sendcore · 空气隔离 QR 加密发送端

**自包含、可迁移**：把整个 `sendcore/` 目录拷到任何电脑（macOS / Windows / Linux），装好依赖即可运行，不依赖本仓库其它文件、不依赖外部数据路径。

## 目录

```
sendcore/
├── main.py / __main__.py   独立入口（CLI 参数、依赖检查、自动生成测试数据）
├── app.py                  Tkinter 窗口轮播界面
├── config.py               KEY / IV / 档位 / 协议常量（集中配置）
├── lt.py                   LT 喷泉码（与手机 receiver2 逐位一致）
├── codec.py                tar.gz 打包 / AES 加密成帧 / QR 渲染
├── requirements.txt        依赖清单
├── wheels/                 离线 whl（当前平台）
├── install_offline.sh      无网安装依赖
├── download_wheels.sh      联网机器下载目标平台 whl
├── run.sh / run.bat        一键启动
└── testdata/               默认传输目录（只发 1 个 50KB 测试文件，首次运行自动生成）
└── testdata_500k/          500KB 大文件测试目录（--src testdata_500k 可选）
```

## 快速开始（有网 / 已装依赖）

```bash
cd sendcore
bash run.sh                      # 默认只发 testdata/ 里的 50KB 测试文件
bash run.sh --src testdata_500k  # 改发 500KB 大文件测试
bash run.sh --src /path/to/dir   # 传指定文件夹
bash run.sh --self-check         # 无窗口全链路自检（不弹窗，验证能否运行）
bash run.sh --profile 2          # 指定 QR 档位 1-5
```
Windows 双击 `run.bat` 或命令行 `run.bat --src D:\data`。

也可直接用 Python 调用：`python3 main.py --src /path/to/dir`（在 `sendcore/` 内），
或从上级目录 `python3 -m sendcore --src /path/to/dir`。

## 迁移到隔离服务器（无外网）

两步：**联网机器下 whl → 拷贝整个目录 → 服务器离线装**。

```bash
# ① 在与目标服务器「同 Python 版本 + 同系统架构」的联网机器上：
cd sendcore
bash download_wheels.sh /path/to/python3

# ② 把整个 sendcore/ 目录拷到隔离服务器（U 盘 etc.）
#    注意：wheels/ 里的二进制 whl 与 Python 版本、平台绑定，
#    目标机不同则需在那台机器上重新执行 ①。

# ③ 在隔离服务器上：
bash install_offline.sh python3
bash run.sh --src /path/to/secret_folder
```

## 与手机端对齐

- `config.py` 顶部 `KEY`(32B)、`IV`(16B) 必须与手机 receiver2 里一致（默认已内置同一组）。
- 也可用 `--key "..." --iv "..."` 临时覆盖。
- 手机端用 `receiver2`（Vision 扫码 + LT 喷泉解码），接收完成后点「导出到『文件』App / 分享」。

## 运行时快捷键

| 键 | 功能 |
|---|---|
| `s` | 切换 LT 喷泉 / 顺序模式（默认 LT 喷泉，不要求顺序） |
| `r` | 输入手机显示的缺失块号，定向补传 |
| `g` | 切 2×2 多码网格 |
| `1`–`5` | 切 QR 档位（默认 3 = v27，1400B/帧） |
| `F11` | 全屏 |
| `Esc` / `q` | 退出 |

## 依赖

`qrcode`、`pycryptodome`、`Pillow` + Python 标准库 `tkinter`。
- macOS：`tkinter` 随 python.org 版 Python 提供；miniforge/miniconda 也自带。
- Ubuntu/Debian：若缺 tkinter，装 `sudo apt install python3-tk`。
