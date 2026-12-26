"""发送端集中配置（与 iPhone receiver2 必须严格一致的参数放在这里）。"""

import os
from qrcode.constants import ERROR_CORRECT_L

# ── 加密与协议 ────────────────────────────────────────────
KEY          = b"0123456789abcdef0123456789abcdef"   # 32 字节，与手机 App 一致
IV           = b"abcdef9876543210"                   # 16 字节，与手机 App 一致
MAGIC        = 0xA3                                  # LT 喷泉帧标识
HEADER_FMT   = ">BHIHHII"                            # magic, sid, seq, k, bs, total_len, hash4
ECC          = ERROR_CORRECT_L                       # 纠错级别 L(7%)，换取更大容量
QR_BORDER    = 1

# ── 待传输内容 ────────────────────────────────────────────
# 默认用包内自带 testdata（只发 50KB 测试文件，首次运行自动生成），拷走整个 sendcore/ 目录即可运行；
# 500KB 大文件测试用 --src testdata_500k；也可用 --src 指向任意文件夹，或改这里写死路径。
PACKAGE_DIR  = os.path.dirname(os.path.abspath(__file__))
SRC_FOLDER   = os.path.join(PACKAGE_DIR, "testdata")
TEST_FILE    = "payload_50k.bin"   # 默认 testdata 里的测试文件名
TEST_SIZE    = 50 * 1024           # 首次运行自动生成的测试文件大小（字节，50KB）
POOL_FACTOR  = 8.0  # 2× 系统块 + 6× LT 帧：实测收齐帧数约从 1050 降到 650（p90 从 1308→~830）

# ── LT 鲁棒孤子分布参数 ───────────────────────────────────
SOLITON_C     = 1.0   # 高 c = 度1帧多 → 最后几块解得更快
SOLITON_DELTA = 0.5
LN2           = 0.6931471805599453

# ── QR 档位表 ─────────────────────────────────────────────
# (名称, 分片字节 chunk, 刷新间隔 ms, 每模块像素 module_px)
# module_px 已从 (10/7/5/4/4) 调小到 (7/5/4/3/3)，二维码物理尺寸缩小约 25%。
# 单模块 ≥3px 时手机对焦屏幕仍可稳定识别；想更大/更小直接改最后一列。
QR_PROFILES = [
    ("v5  微型",   70,  33,  7),   # ~37 模块 → ~273px
    ("v10 小型",  240,  33,  5),   # ~57 模块 → ~295px
    ("v18 中型",  620,  40,  4),   # ~89 模块 → ~364px
    ("v27 大型", 1400, 100,  3),   # 默认；实测 v32(145 模块) → ~441px
    ("v40 极限", 2800,  33,  3),   # ~177 模块 → ~537px
]
DEFAULT_PROFILE = 3  # v27 大型，1400B/帧，速度最优

# ── 多二维码网格模式（按 g 切换）──────────────────────────
QR_COLS     = 1       # 1=单码模式；按 g 切 2×2
QR_ROWS     = 1
GRID_CHUNK  = 240     # 网格中单个 QR 的 payload 字节（v10）
GRID_MS     = 33      # 刷新间隔 ms（~30fps）
GRID_PX     = 3       # 网格中单个 QR 的 module_px
