#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
空气隔离服务器 -> iPhone 二维码加密文件传输 · 发送端 (LT 喷泉码版)
=================================================================
纯终端 CLI，无 GUI、无弹窗、无网络请求。

流程：读取文件夹 -> 内存打包 tar.gz -> LT(Luby Transform)喷泉编码
      -> 紧凑二进制帧 -> AES-256-CBC 加密 -> 二进制直入 QR byte mode
      -> 终端原地轮播 ASCII 二维码。

与旧版差异：
  1. 喷泉码：GF(2)均匀随机 → LT 鲁棒孤子分布（解码 O(K³)→O(K)）
  2. 传输层：Base64 文本 → 二进制直入 QR byte mode（省 33% 膨胀）
  3. 块大小：120 → 800+（单帧密度 6x+）
  4. 纠错：Q(25%) → L(7%)（喷泉码兜底丢帧，低纠错换容量）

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
import math
import random
import hashlib
import tarfile
import signal

import qrcode
from qrcode.constants import ERROR_CORRECT_L, ERROR_CORRECT_M, ERROR_CORRECT_Q, ERROR_CORRECT_H
from Crypto.Cipher import AES
from Crypto.Util.Padding import pad

# ============================================================
# 协议常量
# ============================================================
MAGIC = 0xA3  # LT 喷泉帧标识

# ============================================================
# 可配置参数（两端必须严格一致）
# ============================================================
# AES-256 密钥：必须 32 字节；IV：必须 16 字节。
KEY = b"0123456789abcdef0123456789abcdef"   # 32 bytes
IV  = b"abcdef9876543210"                   # 16 bytes

# 待传输文件夹的绝对路径
SRC_FOLDER = "/Users/faiyer/workspace/wirelesstrans/sender/bigtest"

# 单个源块字节大小。越大 → 单帧数据越多 → QR version 越高 → K 越小。
# 参考（ECC L，byte mode）：bs=800→v24, bs=1000→v27, bs=1200→v30, bs=1500→v32。
# 终端字符 QR 建议不超过 v30，否则相机难以稳定识别。
CHUNK_SIZE = 800

# 二维码切换刷新间隔（秒）。终端刷新率有限，过快导致帧只显示一半（tearing）。
# 60Hz 显示器建议 ≥0.033s（2 帧），手机相机 30fps 建议 ≥0.066s。
SCAN_DELAY = 0.10

# LT 喷泉码符号池倍数：轮播池 ≈ K × POOL_FACTOR。
# LT 码解码开销仅 ~K×1.15 帧（远优于旧均匀码的 ~K），故池可更小。
POOL_FACTOR = 2.2  # 每个源块系统阶段×2 + 20% LT 冗余

# 二维码纠错级别。喷泉码已处理帧丢失，终端建议 L 或 M。
# L=7%  ECC 冗余最少、码容量最大；M=15% 抗终端字符残缺更好。
# 若手机识别率低可改为 ERROR_CORRECT_M。
ERROR_CORRECT = ERROR_CORRECT_L
QR_BORDER = 2

# ============================================================
# LT 码参数（鲁棒孤子分布，与 decimen 对齐）
# ============================================================
SOLITON_C = 0.5
SOLITON_DELTA = 0.5
LN2 = 0.6931471805599453


# ============================================================
# 确定性数学函数（跨语言逐位一致）
# ============================================================

def dlog(x: float) -> float:
    """确定性自然对数。使用范围归约 + atanh 级数，避免各语言 Math.log 的 ulp 差异。
    与 decimen shared/fountain.ts 逐位一致。"""
    e = 0
    m = x
    while m >= 1.5:
        m /= 2.0
        e += 1
    while m < 0.75:
        m *= 2.0
        e -= 1
    z = (m - 1.0) / (m + 1.0)
    z2 = z * z
    term = z
    s = 0.0
    for n in range(1, 22, 2):  # 1, 3, 5, ..., 21
        s += term / n
        term *= z2
    return e * LN2 + 2.0 * s


def splitmix32(seed: int):
    """splitmix32 生成器（decimen 变体）。32 位无符号整数运算。"""
    s = seed & 0xFFFFFFFF
    while True:
        s = (s + 0x9E3779B9) & 0xFFFFFFFF
        t = s ^ (s >> 16)
        t = (t * 0x21F0AAAD) & 0xFFFFFFFF
        t ^= t >> 15
        t = (t * 0x735A2D97) & 0xFFFFFFFF
        t ^= t >> 15
        yield t


def frame_seed(session_id: int, seq: int) -> int:
    """帧种子：由 session_id + seq 确定性派生，跨语言一致。"""
    h = (((session_id + 1) * 0x9E3779B1) & 0xFFFFFFFF) ^ ((seq + 0x85EBCA6B) & 0xFFFFFFFF)
    h &= 0xFFFFFFFF
    h = ((h ^ (h >> 13)) * 0xC2B2AE35) & 0xFFFFFFFF
    return (h ^ (h >> 16)) & 0xFFFFFFFF


def soliton_cdf(k: int) -> list:
    """鲁棒孤子分布的累积分布函数（CDF）。
    返回长为 k 的 list，cdf[d-1] = P(degree ≤ d)。"""
    if k == 1:
        return [1.0]

    R = SOLITON_C * dlog(k / SOLITON_DELTA) * math.sqrt(k)
    R = max(1.0, R)
    spike = min(k, math.ceil(k / R))

    cdf = [0.0] * k
    total = 0.0
    for d in range(1, k + 1):
        # 理想孤子分布 rho
        rho = 1.0 / k if d == 1 else 1.0 / (d * (d - 1))
        # 鲁棒修正 tau
        tau = 0.0
        if d < spike:
            tau = R / (d * k)
        elif d == spike:
            tau = (R * max(0.0, dlog(R / SOLITON_DELTA))) / k
        total += rho + tau
        cdf[d - 1] = total

    # 归一化
    inv_total = 1.0 / total
    for i in range(k):
        cdf[i] *= inv_total
    cdf[k - 1] = 1.0  # 强制闭合
    return cdf


# 模块级 scratch 复用：避免每帧 list(range(k)) 分配 K 个 Python int
_scratch = None
_scratch_k = 0

def frame_indices(k: int, cdf: list, session_id: int, seq: int) -> list:
    """返回该帧参与异或的源块索引列表（长度为度数 d）。
    seq < 2K: 系统阶段（每块发两遍）。"""
    global _scratch, _scratch_k

    # 系统阶段：seq < K → 块=seq；K ≤ seq < 2K → 块=seq-K（重复）
    if seq < k:
        return [seq]
    if seq < 2 * k:
        return [seq - k]

    rng = splitmix32(frame_seed(session_id, seq))

    # 逆 CDF 采样度数 d
    u = next(rng) * (2.0 ** -32)  # [0, 1)
    lo, hi = 0, k - 1
    while lo < hi:
        mid = (lo + hi) >> 1
        if cdf[mid] >= u:
            hi = mid
        else:
            lo = mid + 1
    d = min(k, lo + 1)

    # 选出 d 个不重复的源块索引
    if d > (k >> 3):
        # 大度数：部分 Fisher-Yates（复用 scratch，slice 赋值比 list(range) 快）
        if _scratch is None or _scratch_k < k:
            _scratch = list(range(k))
            _scratch_k = k
        else:
            _scratch[:k] = range(k)  # 复用 list，只重置 k 个 int
        out = []
        for i in range(d):
            j = i + (next(rng) % (k - i))
            _scratch[i], _scratch[j] = _scratch[j], _scratch[i]
            out.append(_scratch[i])
        return out
    else:
        # 小度数：拒绝采样
        seen = set()
        while len(seen) < d:
            seen.add(next(rng) % k)
        return list(seen)


# ============================================================
# 文件打包
# ============================================================

def build_targz_in_memory(src_folder: str) -> bytes:
    """递归打包整个目录为 tar.gz（全程内存，不落地临时文件）。"""
    if not os.path.isdir(src_folder):
        sys.exit(f"[错误] 源文件夹不存在: {src_folder}")
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz", compresslevel=9) as tar:
        base = os.path.basename(os.path.normpath(src_folder)) or "root"
        tar.add(src_folder, arcname=base, recursive=True)
    return buf.getvalue()


# ============================================================
# LT 编码器
# ============================================================

class LTEncoder:
    """LT (Luby Transform) 编码器。

    将 tar.gz 字节切成 K 个等长源块，按鲁棒孤子分布每次编码时
    选择 d 个块做 GF(2) 异或，生成一个编码符号。"""

    def __init__(self, payload: bytes, block_len: int, session_id: int):
        self.k = max(1, (len(payload) + block_len - 1) // block_len)
        self.block_len = block_len
        self.session_id = session_id & 0xFFFF
        self.total_len = len(payload)

        # 末块补零
        padded_len = self.k * block_len
        padded = payload + b"\x00" * (padded_len - len(payload))
        self._blocks = [
            padded[i * block_len:(i + 1) * block_len]
            for i in range(self.k)
        ]

        # 预计算 CDF（只依赖 k）
        self._cdf = soliton_cdf(self.k)

        # 预转为 Python int，后续 XOR 在 C 层面完成，比逐字节循环快 50-100x
        self._block_ints = [int.from_bytes(blk, 'big') for blk in self._blocks]

    def encode(self, seq: int) -> bytes:
        """生成 seq 对应的编码符号。
        seq < 2K: 系统阶段（每源块发两遍，抗丢包）
        seq ≥ 2K: LT 喷泉编码补冗余。"""
        k = self.k
        if seq < k:
            return self._blocks[seq]
        if seq < 2 * k:
            return self._blocks[seq - k]  # 系统重复
        indices = frame_indices(self.k, self._cdf, self.session_id, seq)
        out_int = 0
        for idx in indices:
            out_int ^= self._block_ints[idx]
        return out_int.to_bytes(self.block_len, 'big')


# ============================================================
# 帧构造 & QR 渲染
# ============================================================

def make_lt_frame(encoder: LTEncoder, seq: int, file_hash4: int) -> bytes:
    """构造一个 LT 编码符号的二进制帧并 AES 加密。

    帧布局（AES 加密前）：
        MAGIC(1) + sessionId(2) + seq(4) + k(2) + blockLen(2)
        + totalLen(4) + fileHash4(4) + payload(blockLen)

    返回 AES-CBC 密文 bytes（直接入 QR，无 Base64）。"""
    payload = encoder.encode(seq)
    header = struct.pack(">BHIHHII",
        MAGIC,                    # 1B  unsigned
        encoder.session_id,       # 2B  uint16 BE
        seq & 0xFFFFFFFF,         # 4B  uint32 BE
        encoder.k,                # 2B  uint16 BE
        encoder.block_len,        # 2B  uint16 BE
        encoder.total_len,        # 4B  uint32 BE
        file_hash4 & 0xFFFFFFFF,  # 4B  uint32 BE (MD5 前 4 字节)
    )
    cipher = AES.new(KEY, AES.MODE_CBC, IV)
    return cipher.encrypt(pad(header + payload, AES.block_size))


def render_ascii_qr(data: bytes, force_version: int = None):
    """从 bytes 生成 ASCII 二维码（byte mode），返回 (字符串, version)。"""
    qr = qrcode.QRCode(
        version=force_version,
        error_correction=ERROR_CORRECT,
        border=QR_BORDER,
        box_size=1,
    )
    qr.add_data(data)  # bytes → QR byte mode（8 位字节）
    qr.make(fit=(force_version is None))
    matrix = qr.get_matrix()
    version = qr.version

    # 半块渲染：每字符纵向承载两行
    lines = []
    rows = len(matrix)
    for y in range(0, rows, 2):
        line = []
        for x in range(len(matrix[0])):
            top = matrix[y][x]
            bottom = matrix[y + 1][x] if (y + 1) < rows else False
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


# ============================================================
# 主循环
# ============================================================

def main():
    # 优雅退出
    def _bye(signum, frame):
        sys.stdout.write("\033[?25h")
        print("\n[已终止] 感谢使用，程序退出。")
        sys.exit(0)
    signal.signal(signal.SIGINT, _bye)

    # 参数自检
    if len(KEY) != 32:
        sys.exit(f"[错误] KEY 必须为 32 字节，当前 {len(KEY)} 字节。")
    if len(IV) != 16:
        sys.exit(f"[错误] IV 必须为 16 字节，当前 {len(IV)} 字节。")

    ecc_names = {ERROR_CORRECT_L: "L(7%)", ERROR_CORRECT_M: "M(15%)",
                 ERROR_CORRECT_Q: "Q(25%)", ERROR_CORRECT_H: "H(30%)"}

    print("[1/3] 正在内存打包 tar.gz ...")
    blob = build_targz_in_memory(SRC_FOLDER)
    full_md5 = hashlib.md5(blob).hexdigest()
    file_hash4 = int.from_bytes(hashlib.md5(blob).digest()[:4], "big")
    total_bytes = len(blob)

    # LT 编码设置
    bs = CHUNK_SIZE
    k = (total_bytes + bs - 1) // bs
    session_id = random.randint(1, 0xFFFF)

    print(f"[2/3] 打包完成：{total_bytes:,} 字节，MD5={full_md5}")
    print(f"      LT 编码：K={k} 源块，每块 {bs} B，session={session_id:#06x}")
    print(f"      单帧有效载荷：{bs} B（含 {19}+{bs}={19 + bs} B 帧头+载荷，AES 后 {((19 + bs + 15) // 16) * 16} B）")

    # 创建编码器并预生成符号池
    encoder = LTEncoder(blob, bs, session_id)
    pool_size = max(32, int(k * POOL_FACTOR) + 16)

    print(f"[3/3] 正在预生成 LT 喷泉符号池（{pool_size} 个）...")
    qr_bytes_list = []
    for seq in range(pool_size):
        ct = make_lt_frame(encoder, seq, file_hash4)
        qr_bytes_list.append(ct)
        if (seq + 1) % 1000 == 0 or seq + 1 == pool_size:
            print(f"      生成帧 ... {seq + 1}/{pool_size}")

    # 探测统一 QR version（所有帧数据长度相同 → 只探首帧）
    probe = qrcode.QRCode(error_correction=ERROR_CORRECT, border=QR_BORDER, box_size=1)
    probe.add_data(qr_bytes_list[0])
    probe.make(fit=True)
    max_ver = probe.version

    # 预渲染全部 ASCII QR（最耗时步骤）
    print(f"      正在预渲染 {len(qr_bytes_list)} 帧 ASCII QR (Version {max_ver})...")
    frames = []
    for i, b in enumerate(qr_bytes_list):
        art, _ = render_ascii_qr(b, force_version=max_ver)
        frames.append(art)
        if (i + 1) % 50 == 0 or i + 1 == len(frames):
            print(f"      ... {i + 1}/{len(frames)} 帧已渲染")

    qr_side = 17 + 4 * max_ver + 2 * QR_BORDER
    ecc_label = ecc_names.get(ERROR_CORRECT, "?")

    print(f"      符号池：{len(frames)} 个，QR Version {max_ver}（{qr_side}×{qr_side} 模块），ECC {ecc_label}")
    print(f"      切换间隔 {SCAN_DELAY}s，预计收齐需 ~{k * 1.15 * SCAN_DELAY:.0f}s（含丢帧余量）")
    print("      3 秒后开始无限轮播（每圈随机，凑够 ≈K×1.15 个即可解出），Ctrl+C 终止 ...")
    time.sleep(3)

    sys.stdout.write("\033[?25l")
    sys.stdout.write("\033[2J")
    order = list(range(len(frames)))
    shown = 0

    try:
        while True:
            random.shuffle(order)
            for idx in order:
                shown += 1
                sys.stdout.write("\033[H")
                info = (f" LT 符号 #{shown}   K={k}   session={session_id:#06x}   "
                        f"池={len(frames)}   间隔:{SCAN_DELAY}s   "
                        f"ECC:{ecc_label}   MD5:{full_md5[:8]}...")
                sys.stdout.write(info + "\033[K\n")
                sys.stdout.write(frames[idx].replace("\n", "\033[K\n") + "\033[K\n")
                sys.stdout.write("\033[J")
                sys.stdout.flush()
                time.sleep(SCAN_DELAY)
    finally:
        sys.stdout.write("\033[?25h")
        print()  # 恢复光标后的换行


if __name__ == "__main__":
    main()
