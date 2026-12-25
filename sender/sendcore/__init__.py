"""空气隔离 QR 传输发送端核心库。

用法：
    from sendcore import (config, LTEncoder, build_targz, file_hash4,
                          make_frame, probe_version, make_qr_image)
"""

from . import config, app
from .config import (
    KEY, IV, MAGIC, HEADER_FMT, ECC, QR_BORDER,
    SRC_FOLDER, POOL_FACTOR, QR_PROFILES, DEFAULT_PROFILE,
    QR_COLS, QR_ROWS, GRID_CHUNK, GRID_MS, GRID_PX,
)
from .lt import LTEncoder, dlog, splitmix32, frame_seed, soliton_cdf, frame_indices
from .codec import build_targz, file_hash4, make_frame, probe_version, make_qr_image

__all__ = [
    "config", "KEY", "IV", "MAGIC", "HEADER_FMT", "ECC", "QR_BORDER",
    "SRC_FOLDER", "POOL_FACTOR", "QR_PROFILES", "DEFAULT_PROFILE",
    "QR_COLS", "QR_ROWS", "GRID_CHUNK", "GRID_MS", "GRID_PX",
    "LTEncoder", "dlog", "splitmix32", "frame_seed", "soliton_cdf", "frame_indices",
    "build_targz", "file_hash4", "make_frame", "probe_version", "make_qr_image",
]
