"""打包、加密成帧、QR 图像渲染。"""

import base64
import hashlib
import io
import os
import struct
import sys
import tarfile

import qrcode
from Crypto.Cipher import AES
from Crypto.Util.Padding import pad
from PIL import Image

from .config import ECC, HEADER_FMT, IV, KEY, MAGIC, QR_BORDER


def build_targz(src):
    """内存打包整个目录为 tar.gz，不落临时磁盘文件。"""
    if not os.path.isdir(src):
        sys.exit(f"文件夹不存在: {src}")
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz", compresslevel=9) as tar:
        base = os.path.basename(os.path.normpath(src)) or "root"
        tar.add(src, arcname=base, recursive=True)
    return buf.getvalue()


def file_hash4(blob):
    """完整 tar.gz 的 MD5 前 4 字节（大端 uint32）。"""
    return int.from_bytes(hashlib.md5(blob).digest()[:4], "big")


def make_frame(encoder, seq, blob_len, session_id, hash4, key=KEY, iv=IV):
    """生成一个加密后的 Base64 帧，直接喂给二维码。"""
    payload = encoder.encode(seq)
    header = struct.pack(HEADER_FMT,
        MAGIC, session_id, seq & 0xFFFFFFFF,
        encoder.k, encoder.block_len, blob_len, hash4 & 0xFFFFFFFF)
    cipher = AES.new(key, AES.MODE_CBC, iv)
    ct = cipher.encrypt(pad(header + payload, AES.block_size))
    return base64.b64encode(ct)


def probe_version(data):
    """探测该数据所需的最小 QR version。"""
    q = qrcode.QRCode(error_correction=ECC, border=QR_BORDER, box_size=1)
    q.add_data(data)
    q.make(fit=True)
    return q.version


def make_qr_image(data_bytes, force_version, module_px):
    """直接从 bytes 生成 QR PIL Image（RGB 模式，白底黑码）。"""
    qr = qrcode.QRCode(version=force_version, error_correction=ECC,
                       border=QR_BORDER, box_size=1)
    qr.add_data(data_bytes)
    qr.make(fit=(force_version is None))
    img = qr.make_image(fill_color="black", back_color="white").convert("RGB")
    if module_px > 1:
        w, h = img.size
        img = img.resize((w * module_px, h * module_px), Image.NEAREST)
    return img
