#!/usr/bin/env python3
"""生成 LT 喷泉码测试向量（JSON），供 Dart 端跨平台验证。"""

import io, os, sys, json, struct, math, hashlib, tarfile, base64

# 添加当前目录到 path 以便导入 qr_sender 的数学函数
sys.path.insert(0, os.path.dirname(__file__))
from qr_sender import (
    dlog, splitmix32, frame_seed, soliton_cdf, frame_indices,
    LTEncoder, make_lt_frame, build_targz_in_memory,
    KEY, IV,
)

# 使用 sample 文件夹作为测试数据
SRC = os.path.join(os.path.dirname(__file__), "sample")

# 小 CHUNK_SIZE 以便测试覆盖多块场景
TEST_CHUNK = 64
TEST_SESSION = 0xCAFE

print("打包 sample 文件夹 ...")
blob = build_targz_in_memory(SRC)
full_md5 = hashlib.md5(blob).hexdigest()
file_hash4 = int.from_bytes(hashlib.md5(blob).digest()[:4], "big")
total_bytes = len(blob)

k = (total_bytes + TEST_CHUNK - 1) // TEST_CHUNK
print(f"tar.gz: {total_bytes} bytes, K={k}, blockLen={TEST_CHUNK}")

encoder = LTEncoder(blob, TEST_CHUNK, TEST_SESSION)

# 生成足够的帧（K×2 确保可以完整解码）
pool = max(k * 2, 32)
frames = []
for seq in range(pool):
    ct = make_lt_frame(encoder, seq, file_hash4)
    frames.append(base64.b64encode(ct).decode("ascii"))

# 保存 2 倍 K 帧以提供冗余（Dart 可能不需要全部）
out = {
    "key": KEY.decode("ascii"),
    "iv": IV.decode("ascii"),
    "k": k,
    "blockLen": TEST_CHUNK,
    "totalLen": total_bytes,
    "sessionId": TEST_SESSION,
    "md5": full_md5,
    "fileHash4": file_hash4,
    "frames": frames,
    "_note": f"LT fountain format. Receiver needs ~{int(k * 1.15)} frames to decode. {len(frames)} provided.",
}

OUTPUT = os.path.join(os.path.dirname(__file__), "..", "receiver", "test", "fountain_vectors.json")
os.makedirs(os.path.dirname(OUTPUT), exist_ok=True)
with open(OUTPUT, "w") as f:
    json.dump(out, f, indent=2)
print(f"测试向量已写入: {OUTPUT}")
print(f"  K={k}, blockLen={TEST_CHUNK}, {len(frames)} 帧, sessionId=0x{TEST_SESSION:04X}")
print(f"  MD5={full_md5}")
