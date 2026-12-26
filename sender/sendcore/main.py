#!/usr/bin/env python3
"""sendcore 独立入口：python3 -m sendcore [选项]

拷走整个 sendcore/ 目录到任意电脑，装好依赖即可运行，不依赖本仓库其它文件。
"""

import argparse
import hashlib
import os
import sys

# 允许直接执行 sendcore/main.py（此时 sys.path[0] 是 sendcore/ 本身）
if __package__ in (None, ""):
    sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    from sendcore import config
    from sendcore.codec import build_targz, file_hash4, make_frame, probe_version, make_qr_image
    from sendcore.lt import LTEncoder
else:
    from . import config
    from .codec import build_targz, file_hash4, make_frame, probe_version, make_qr_image
    from .lt import LTEncoder


def check_deps():
    """启动前检查依赖，缺失时给出精确安装命令。"""
    missing = []
    for mod, pkg in [("qrcode", "qrcode"), ("Crypto", "pycryptodome"),
                     ("PIL", "Pillow"), ("tkinter", "tkinter(标准库)")]:
        try:
            __import__(mod)
        except ImportError:
            missing.append(pkg)
    if missing:
        sys.exit(
            "缺少依赖: " + ", ".join(missing) + "\n"
            "有网:     pip install -r requirements.txt\n"
            "无网(离线): bash install_offline.sh\n"
            "(tkinter 若缺失，macOS 用 python.org 版 Python / Ubuntu 装 python3-tk)"
        )


def ensure_testdata(src):
    """默认 testdata 缺文件时自动补齐 500KB 与 50KB 随机测试文件，保证开箱即跑。"""
    os.makedirs(src, exist_ok=True)
    for name, size in (("payload.bin", config.TEST_SIZE),
                       ("payload_50k.bin", config.TEST_SIZE_SMALL)):
        path = os.path.join(src, name)
        if os.path.isfile(path) and os.path.getsize(path) > 0:
            continue
        with open(path, "wb") as f:
            f.write(os.urandom(size))
        print(f"已自动生成测试文件: {path} ({size:,} B)")


def self_check(src):
    """无窗口全链路自检：打包 → LT 编码 → 加密 → 首帧 QR 生成。"""
    blob = build_targz(src)
    h4 = file_hash4(blob)
    bs = config.QR_PROFILES[config.DEFAULT_PROFILE][1]
    enc = LTEncoder(blob, bs, 1)
    k = enc.k
    pool = max(32, int(k * config.POOL_FACTOR) + 16)
    # 取首帧、系统帧、喷泉帧各一帧验证
    for seq in (0, min(k - 1, pool - 1), min(2 * k, pool - 1)):
        frame = make_frame(enc, seq, len(blob), 1, h4, config.KEY, config.IV)
        v = probe_version(frame)
        make_qr_image(frame, v, config.QR_PROFILES[config.DEFAULT_PROFILE][3])
    print(f"自检通过: {len(blob):,} B  K={k}  pool={pool}  "
          f"MD5={hashlib.md5(blob).hexdigest()}  KEY={len(config.KEY)}B IV={len(config.IV)}B")


def main(argv=None):
    ap = argparse.ArgumentParser(description="空气隔离 QR 加密发送端")
    ap.add_argument("--src", default=config.SRC_FOLDER, help="待传输文件夹（默认包内 testdata）")
    ap.add_argument("--profile", type=int, default=config.DEFAULT_PROFILE + 1,
                    help=f"QR 档位 1-{len(config.QR_PROFILES)}（默认 {config.DEFAULT_PROFILE + 1}）")
    ap.add_argument("--key", help="覆盖 32 字节 AES KEY（须与手机端一致）")
    ap.add_argument("--iv", help="覆盖 16 字节 AES IV（须与手机端一致）")
    ap.add_argument("--self-check", action="store_true", help="无窗口全链路自检后退出")
    args = ap.parse_args(argv)

    check_deps()
    if args.key is not None:
        config.KEY = args.key.encode()
    if args.iv is not None:
        config.IV = args.iv.encode()
    if len(config.KEY) != 32 or len(config.IV) != 16:
        sys.exit(f"KEY 需 32 字节（当前 {len(config.KEY)}），IV 需 16 字节（当前 {len(config.IV)}）")
    if not 1 <= args.profile <= len(config.QR_PROFILES):
        sys.exit(f"档位需在 1-{len(config.QR_PROFILES)}")
    config.DEFAULT_PROFILE = args.profile - 1

    src = os.path.abspath(args.src)
    if src == os.path.abspath(config.SRC_FOLDER):
        ensure_testdata(src)
    if not os.path.isdir(src):
        sys.exit(f"文件夹不存在: {src}")

    print("打包 tar.gz…")
    blob = build_targz(src)
    if args.self_check:
        self_check(src)
        return

    if __package__ in (None, ""):
        from sendcore.app import run_window
    else:
        from .app import run_window
    run_window(blob)


if __name__ == "__main__":
    main()
