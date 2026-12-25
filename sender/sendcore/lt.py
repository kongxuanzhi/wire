"""LT (Luby Transform) 喷泉码：鲁棒孤子分布 + 编码器。

与 receiver2/Sources/FountainDecoder.swift、qr_sender.py 逐位一致。
"""

import math

from .config import SOLITON_C, SOLITON_DELTA, LN2


def dlog(x):
    e, m = 0, x
    while m >= 1.5:
        m /= 2.0
        e += 1
    while m < 0.75:
        m *= 2.0
        e -= 1
    z = (m - 1) / (m + 1)
    z2, term, s = z * z, z, 0.0
    for n in range(1, 22, 2):
        s += term / n
        term *= z2
    return e * LN2 + 2 * s


def splitmix32(seed):
    s = seed & 0xFFFFFFFF
    while True:
        s = (s + 0x9E3779B9) & 0xFFFFFFFF
        t = s ^ (s >> 16)
        t = (t * 0x21F0AAAD) & 0xFFFFFFFF
        t ^= t >> 15
        t = (t * 0x735A2D97) & 0xFFFFFFFF
        t ^= t >> 15
        yield t


def frame_seed(sid, seq):
    h = (((sid + 1) * 0x9E3779B1) & 0xFFFFFFFF) ^ ((seq + 0x85EBCA6B) & 0xFFFFFFFF)
    h &= 0xFFFFFFFF
    h = ((h ^ (h >> 13)) * 0xC2B2AE35) & 0xFFFFFFFF
    return (h ^ (h >> 16)) & 0xFFFFFFFF


def soliton_cdf(k):
    if k == 1:
        return [1.0]
    R = max(1.0, SOLITON_C * dlog(k / SOLITON_DELTA) * (k ** 0.5))
    spike = min(k, math.ceil(k / R))
    cdf, total = [0.0] * k, 0.0
    for d in range(1, k + 1):
        rho = 1.0 / k if d == 1 else 1.0 / (d * (d - 1))
        tau = 0.0
        if d < spike:
            tau = R / (d * k)
        elif d == spike:
            tau = (R * max(0.0, dlog(R / SOLITON_DELTA))) / k
        total += rho + tau
        cdf[d - 1] = total
    inv = 1.0 / total
    for i in range(k):
        cdf[i] *= inv
    cdf[k - 1] = 1.0
    return cdf


# 模块级 scratch 复用：避免每帧 list(range(k)) 分配 K 个 Python int
_scratch = None
_scratch_k = 0


def frame_indices(k, cdf, sid, seq):
    global _scratch, _scratch_k
    if seq < k:
        return [seq]
    if seq < 2 * k:
        return [seq - k]  # 第二遍系统拷贝
    rng = splitmix32(frame_seed(sid, seq))
    u = next(rng) * (2.0 ** -32)
    lo, hi = 0, k - 1
    while lo < hi:
        mid = (lo + hi) >> 1
        if cdf[mid] >= u:
            hi = mid
        else:
            lo = mid + 1
    d = min(k, lo + 1)
    if d > (k >> 3):
        # 大度数：部分 Fisher-Yates（复用 scratch，slice 赋值比 list(range) 快）
        if _scratch is None or _scratch_k < k:
            _scratch = list(range(k))
            _scratch_k = k
        else:
            _scratch[:k] = range(k)
        out = []
        for i in range(d):
            j = i + (next(rng) % (k - i))
            _scratch[i], _scratch[j] = _scratch[j], _scratch[i]
            out.append(_scratch[i])
        return out
    else:
        seen = set()
        while len(seen) < d:
            seen.add(next(rng) % k)
        return list(seen)


class LTEncoder:
    def __init__(self, payload, block_len, session_id):
        self.k = max(1, (len(payload) + block_len - 1) // block_len)
        self.block_len = block_len
        self.session_id = session_id & 0xFFFF
        self.total_len = len(payload)
        padded = payload + b"\x00" * (self.k * block_len - len(payload))
        self._blocks = [padded[i * block_len:(i + 1) * block_len] for i in range(self.k)]
        # 预转为 Python int，后续 XOR 在 C 层面完成，比逐字节循环快 50-100x
        self._block_ints = [int.from_bytes(blk, 'big') for blk in self._blocks]
        self._cdf = soliton_cdf(self.k)

    def encode(self, seq):
        k = self.k
        if seq < k:
            return self._blocks[seq]
        if seq < 2 * k:
            return self._blocks[seq - k]  # 第二遍系统拷贝
        # LT 喷泉阶段：seq ≥ 2K，瀑布收尾
        indices = frame_indices(self.k, self._cdf, self.session_id, seq)
        out_int = 0
        for idx in indices:
            out_int ^= self._block_ints[idx]
        return out_int.to_bytes(self.block_len, 'big')
