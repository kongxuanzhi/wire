#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
空气隔离服务器 -> iPhone 二维码加密文件传输 · 发送端
=====================================================
纯终端 CLI，无 GUI、无弹窗、无网络请求。
流程：读取文件夹 -> 内存打包 tar.gz -> 固定字节分片 -> 每片组装紧凑二进制报文
      -> AES-256-CBC 加密 -> Base64 -> 终端原地轮播 ASCII 二维码。

依赖(离线 whl 安装即可)：qrcode、pycryptodome
    pip install --no-index --find-links=./wheels qrcode pycryptodome
运行：python3 qr_sender.py
终止：Ctrl+C
"""

import io
import os
import sys
import time
import struct
import base64
import random
import hashlib
import tarfile
import signal

import qrcode
from qrcode.constants import ERROR_CORRECT_Q
from Crypto.Cipher import AES
from Crypto.Util.Padding import pad

# 协议魔数：标识本传输协议，接收端据此快速排除无关二维码。
# 0xA2 = 喷泉码(GF(2) 随机线性)帧。
MAGIC = b"\xA2"

# ============================================================
# 可配置参数（两端必须严格一致）
# ============================================================
# AES-256 密钥：必须 32 字节；IV：必须 16 字节。iPhone 端填写完全相同的字符串。
KEY = b"0123456789abcdef0123456789abcdef"   # 32 bytes
IV  = b"abcdef9876543210"                   # 16 bytes

# 待传输文件夹的绝对路径
SRC_FOLDER = "/Users/faiyer/workspace/wirelesstrans/sender/bigtest"

# 单个源块字节大小（喷泉码块长）。小 -> 二维码小但 K 大（手机高斯消元更慢）；
# 大 -> 二维码大但 K 小、消元快。大文件应调大以压低 K。
# 参考(1MB≈161KB压缩)：bs=24→K6714(消元过慢)、bs=120→K1343/V11(推荐)、bs=162→K995/V13。
# 小文件(几十KB)可用 24→V4 最小码。必须为 3 的倍数。
CHUNK_SIZE = 120

# 二维码切换刷新间隔（秒）。越小闪烁越快、越接近“肉眼看不清”，但过快会超出手机相机采样率
# 导致单帧命中率下降（靠无限轮播补齐仍能收完）。默认 0.05s≈20fps。可按需在 0.04~0.12 间调。
SCAN_DELAY = 0.15

# 喷泉码符号池倍数：池大小 ≈ K×POOL_FACTOR。越大池内不同符号越多，抗丢包越从容；
# 接收端凑够任意 ≈K 个线性无关符号即可解出。1.5~2.0 之间较合适。
POOL_FACTOR = 1.7

# 二维码纠错级别与显示边框。Q 级(25%)容错，抗手机晃动/运动模糊/局部反光；
# CHUNK=24 下用 Q 与 M 同为 Version4，尺寸不变却更抗错。想更强可改 ERROR_CORRECT_H(30%，+2行)。
ERROR_CORRECT = ERROR_CORRECT_Q
QR_BORDER = 2

# ============================================================
# 内部实现
# ============================================================

def build_targz_in_memory(src_folder: str) -> bytes:
    """递归打包整个目录为 tar.gz（全程内存，不落地临时文件）。"""
    if not os.path.isdir(src_folder):
        sys.exit(f"[错误] 源文件夹不存在: {src_folder}")
    buf = io.BytesIO()
    # mtime 固定为 0，保证同一目录多次打包字节一致（便于调试/校验）。
    with tarfile.open(fileobj=buf, mode="w:gz", compresslevel=9) as tar:
        base = os.path.basename(os.path.normpath(src_folder)) or "root"
        tar.add(src_folder, arcname=base, recursive=True)
    return buf.getvalue()


def make_qr_frame(total: int, index: int, chunk: bytes) -> str:
    """[旧·顺序模式] 构造精简二进制报文并加密（保留备用）。MAGIC 需为 0xA1。"""
    header = b"\xA1" + struct.pack(">HH", total, index)
    cipher = AES.new(KEY, AES.MODE_CBC, IV)
    ct = cipher.encrypt(pad(header + chunk, AES.block_size))
    return base64.b64encode(ct).decode("ascii")


# ============================================================
# 喷泉码（GF(2) 随机线性）—— 两端必须逐位一致
# ============================================================

def mix32(z: int) -> int:
    """splitmix32 终结器：把输入充分雪崩为 32 位无符号，跨语言可复现。"""
    z &= 0xFFFFFFFF
    z = (z + 0x9E3779B9) & 0xFFFFFFFF
    z ^= z >> 16
    z = (z * 0x85EBCA6B) & 0xFFFFFFFF
    z ^= z >> 13
    z = (z * 0xC2B2AE35) & 0xFFFFFFFF
    z ^= z >> 16
    return z & 0xFFFFFFFF


def coeff_words(seed: int, k: int) -> list:
    """由种子确定性生成长度 ceil(k/32) 的 32 位系数字数组（每比特=某源块是否参与异或）。
    超过 k 的高位清零。接收端用同样算法还原，从而无需在帧里携带系数向量。"""
    nwords = (k + 31) // 32
    base = mix32(seed ^ 0xDEADBEEF)
    words = [mix32((base + (w + 1) * 0x9E3779B9) & 0xFFFFFFFF) for w in range(nwords)]
    rem = k & 31
    if rem:
        words[-1] &= (1 << rem) - 1
    return words


def make_fountain_frame(k: int, seed: int, blocks: list, bs: int) -> str:
    """构造一个喷泉编码符号并加密为二维码文本。
    帧布局（AES 前）：MAGIC(1) + K uint16 大端 + seed uint32 大端 + payload(bs 字节)。
    payload = 系数为 1 的源块的 GF(2) 异或。返回 None 表示该种子系数全 0（跳过）。"""
    words = coeff_words(seed, k)
    payload = bytearray(bs)
    any_bit = False
    for j in range(k):
        if (words[j >> 5] >> (j & 31)) & 1:
            any_bit = True
            blk = blocks[j]
            for b in range(bs):
                payload[b] ^= blk[b]
    if not any_bit:
        return None
    header = MAGIC + struct.pack(">HI", k, seed)
    cipher = AES.new(KEY, AES.MODE_CBC, IV)
    ct = cipher.encrypt(pad(header + bytes(payload), AES.block_size))
    return base64.b64encode(ct).decode("ascii")


def render_ascii_qr(data: str, force_version: int = None) -> str:
    """生成紧凑的 ASCII 二维码字符串（使用上下半块字符，双行合一，节省纵向空间）。
    force_version 指定后，所有帧强制使用同一版本渲染，保证每帧尺寸完全一致（不跳动）。"""
    qr = qrcode.QRCode(version=force_version, error_correction=ERROR_CORRECT,
                       border=QR_BORDER, box_size=1)
    qr.add_data(data)
    qr.make(fit=(force_version is None))
    matrix = qr.get_matrix()
    version = qr.version

    # 半块渲染：每个字符纵向承载两行模块。True=黑模块。
    # 前景/背景对调，确保终端浅色/深色下均以“黑模块=实心”呈现（打印为白底黑块最稳）。
    lines = []
    rows = len(matrix)
    for y in range(0, rows, 2):
        line = []
        for x in range(len(matrix[0])):
            top = matrix[y][x]
            bottom = matrix[y + 1][x] if (y + 1) < rows else False
            # 黑模块用实心块。上下组合：
            if top and bottom:
                line.append("█")
            elif top and not bottom:
                line.append("▀")
            elif not top and bottom:
                line.append("▄")
            else:
                line.append(" ")
        lines.append("".join(line))
    return "\n".join(lines), version


def main():
    # 优雅退出
    def _bye(signum, frame):
        sys.stdout.write("\033[?25h")  # 恢复光标
        print("\n[已终止] 感谢使用，程序退出。")
        sys.exit(0)
    signal.signal(signal.SIGINT, _bye)

    # 参数自检
    if len(KEY) != 32:
        sys.exit(f"[错误] KEY 必须为 32 字节，当前 {len(KEY)} 字节。")
    if len(IV) != 16:
        sys.exit(f"[错误] IV 必须为 16 字节，当前 {len(IV)} 字节。")
    if CHUNK_SIZE % 3 != 0:
        print(f"[提示] CHUNK_SIZE={CHUNK_SIZE} 非 3 的倍数，接收端将按分片单独解码，仍可正常工作。")

    print("[1/3] 正在内存打包 tar.gz ...")
    blob = build_targz_in_memory(SRC_FOLDER)
    full_md5 = hashlib.md5(blob).hexdigest()
    total_bytes = len(blob)

    # 喷泉码：把压缩包切成 K 个等长源块（末块补零，gzip 解压忽略尾零）。
    bs = CHUNK_SIZE
    k = (total_bytes + bs - 1) // bs
    padded = blob + b"\x00" * (k * bs - total_bytes)
    blocks = [padded[i * bs:(i + 1) * bs] for i in range(k)]
    print(f"[2/3] 打包完成：{total_bytes} 字节，MD5={full_md5}")
    print(f"      喷泉编码：K={k} 源块，每块 {bs} 字节，切换间隔 {SCAN_DELAY}s")

    # 预生成一个编码符号池（数量 = K×POOL_FACTOR + 余量）。
    # 接收端只要凑够任意 ≈K 个线性无关符号即可解出，无需针对特定分片补扫。
    print("[3/3] 正在预生成喷泉符号 ...")
    pool = int(k * POOL_FACTOR) + 32
    qr_texts = []
    seed = 0
    while len(qr_texts) < pool:
        f = make_fountain_frame(k, seed, blocks, bs)
        seed += 1
        if f is not None:
            qr_texts.append(f)

    # 探测统一版本，全部符号同尺寸渲染（不跳动）。
    max_ver = 0
    for t in qr_texts:
        probe = qrcode.QRCode(error_correction=ERROR_CORRECT, border=QR_BORDER, box_size=1)
        probe.add_data(t)
        probe.make(fit=True)
        max_ver = max(max_ver, probe.version)
    frames = [render_ascii_qr(t, force_version=max_ver)[0] for t in qr_texts]
    qr_side = 17 + 4 * max_ver + 2 * QR_BORDER

    print(f"      符号池：{len(frames)} 个，二维码 Version{max_ver}（{qr_side}×{qr_side} 模块），纠错级别 Q")
    print("      3 秒后开始无限轮播（每圈随机，凑够 ≈K 个即可解出），Ctrl+C 终止 ...")
    time.sleep(3)

    sys.stdout.write("\033[?25l")  # 隐藏光标，减少闪烁
    sys.stdout.write("\033[2J")     # 进入轮播前整屏清一次，之后只做原地覆盖
    order = list(range(len(frames)))
    shown = 0
    try:
        while True:
            # 喷泉码下顺序无关，每圈随机打乱以避免采样率混叠。
            random.shuffle(order)
            for idx in order:
                shown += 1
                sys.stdout.write("\033[H")
                header = (f" 喷泉符号 {shown}   K={k}   池={len(frames)}   "
                          f"间隔:{SCAN_DELAY}s   Ctrl+C 退出 ")
                sys.stdout.write(header + "\033[K\n")
                sys.stdout.write(frames[idx].replace("\n", "\033[K\n") + "\033[K\n")
                sys.stdout.write("\033[J")
                sys.stdout.flush()
                time.sleep(SCAN_DELAY)
    finally:
        sys.stdout.write("\033[?25h")


if __name__ == "__main__":
    main()
