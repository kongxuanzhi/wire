#!/usr/bin/env python3
"""
LT 喷泉码 QR 发送端 · 直接窗口显示版
======================================
零依赖（Tkinter + PIL 均为 Python 内置），无需浏览器、无需服务器。
打开即全屏轮播 QR 码，手机扫码即可接收。

用法：python3 qr_window.py
退出：Esc / Ctrl+C / 关闭窗口
"""

import base64, io, os, sys, math, random, struct, time
import hashlib, tarfile
import tkinter as tk
from tkinter import messagebox

import qrcode
from qrcode.constants import ERROR_CORRECT_L
from Crypto.Cipher import AES
from Crypto.Util.Padding import pad
from PIL import Image, ImageDraw

# ═══════════════════════════════════════════════════════════
# 配置
# ═══════════════════════════════════════════════════════════
KEY          = b"0123456789abcdef0123456789abcdef"
IV           = b"abcdef9876543210"
SRC_FOLDER   = os.path.join(os.path.dirname(__file__), "bigtest")
POOL_FACTOR  = 4.0  # 2× 系统 + 2× LT（系统快速启动 + LT 瀑布收尾）
ECC          = ERROR_CORRECT_L
QR_BORDER    = 1

# QR 档位（运行时按 1-5 切换）
# 越小检测越快，越大单帧数据多。按需选择最优。
QR_PROFILES = [
    ("v5  微型",     70,  33, 10),  # 37×37 ~370px, 检测 ~30fps
    ("v10 小型",    240,  33,  7),  # 57×57 ~399px
    ("v18 中型",    620,  40,  5),  # 89×89 ~445px
    ("v27 大型",   1400, 100,  4),  # 125×125 ~500px, 100ms=10fps 匹配 ~6fps 手机
    ("v40 极限",   2800,  33,  4),  # 177×177 ~708px
]
DEFAULT_PROFILE = 3  # v27 大型（125×125, chunk=1400, 3fps×1400B≈4.2KB/s，数据密度最优）

# 多二维码网格模式：同时显示 QR_COLS×QR_ROWS 个小 QR（v10），手机一次采多个
# 4×240B×10fps = 9.6 KB/s 有效带宽 ≈ 第三方项目水平
QR_COLS      = 1       # 列数（1=单码模式，按 1-5 切档位；g=2×2 网格）
QR_ROWS      = 1       # 行数
GRID_CHUNK   = 240     # 网格中单个 QR 的 payload 字节（v10 档位，57×57 模块）
GRID_MS      = 33      # 网格刷新间隔 ms（~30fps）
GRID_PX      = 4       # 网格中单个 QR 的 module 像素

MAGIC       = 0xA3
SOLITON_C   = 1.0  # 高 c=度1帧多→最后几块解得更快
SOLITON_DELTA = 0.5
LN2         = 0.6931471805599453

# ═══════════════════════════════════════════════════════════
# LT 数学（与 qr_sender.py / Dart 逐位一致）
# ═══════════════════════════════════════════════════════════

def dlog(x):
    e, m = 0, x
    while m >= 1.5: m /= 2.0; e += 1
    while m < 0.75: m *= 2.0; e -= 1
    z = (m - 1) / (m + 1)
    z2, term, s = z * z, z, 0.0
    for n in range(1, 22, 2): s += term / n; term *= z2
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
    if k == 1: return [1.0]
    R = max(1.0, SOLITON_C * dlog(k / SOLITON_DELTA) * math.sqrt(k))
    spike = min(k, math.ceil(k / R))
    cdf, total = [0.0] * k, 0.0
    for d in range(1, k + 1):
        rho = 1.0 / k if d == 1 else 1.0 / (d * (d - 1))
        tau = 0.0
        if d < spike: tau = R / (d * k)
        elif d == spike: tau = (R * max(0.0, dlog(R / SOLITON_DELTA))) / k
        total += rho + tau; cdf[d - 1] = total
    inv = 1.0 / total
    for i in range(k): cdf[i] *= inv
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
        if cdf[mid] >= u: hi = mid
        else: lo = mid + 1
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
        while len(seen) < d: seen.add(next(rng) % k)
        return list(seen)

# ═══════════════════════════════════════════════════════════
# 打包 & 编码
# ═══════════════════════════════════════════════════════════

def build_targz(src):
    if not os.path.isdir(src): sys.exit(f"文件夹不存在: {src}")
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz", compresslevel=9) as tar:
        base = os.path.basename(os.path.normpath(src)) or "root"
        tar.add(src, arcname=base, recursive=True)
    return buf.getvalue()

class LTEncoder:
    def __init__(self, payload, block_len, session_id):
        self.k = max(1, (len(payload) + block_len - 1) // block_len)
        self.block_len = block_len
        self.session_id = session_id & 0xFFFF
        self.total_len = len(payload)
        padded = payload + b"\x00" * (self.k * block_len - len(payload))
        self._blocks = [padded[i*block_len:(i+1)*block_len] for i in range(self.k)]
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

# ═══════════════════════════════════════════════════════════
# QR 渲染
# ═══════════════════════════════════════════════════════════

def make_qr_image(data_bytes, force_version, module_px):
    """直接从 bytes 生成 QR PIL Image（RGB 模式，白底黑码）。"""
    qr = qrcode.QRCode(version=force_version, error_correction=ECC,
                       border=QR_BORDER, box_size=1)
    qr.add_data(data_bytes)
    qr.make(fit=(force_version is None))
    # 用库内置渲染，输出 "L" 灰度图，0=黑 255=白
    img = qr.make_image(fill_color="black", back_color="white")
    img = img.convert("RGB")
    if module_px > 1:
        w, h = img.size
        img = img.resize((w * module_px, h * module_px), Image.NEAREST)
    return img

# ═══════════════════════════════════════════════════════════
# Tkinter 窗口
# ═══════════════════════════════════════════════════════════

class QRSenderApp:
    def __init__(self, root, blob, full_md5):
        self.root = root
        self.root.configure(bg="black")
        self._blob = blob
        self._full_md5 = full_md5
        self._file_hash4 = int.from_bytes(hashlib.md5(blob).digest()[:4], "big")
        self._profile_idx = DEFAULT_PROFILE
        self._tick_id = None  # after id，用于取消旧定时器
        self._retransmit_frames = []  # 定向补传帧列表
        self._encoder = None          # LT 编码器引用（补传用）
        self._sequential = False      # 顺序模式（s 键切换）

        # UI
        self.info = tk.Label(root, fg="#8cf", bg="black", font=("Menlo", 12))
        self.info.pack(pady=(8, 0))
        self.qr_label = tk.Label(root, bg="white")
        self.qr_label.pack(expand=True, fill="both", padx=10, pady=5)

        # 按键
        root.bind("<Escape>", lambda e: self._exit_retransmit() if self._retransmit_frames else self._safe_quit())
        root.bind("<F11>", lambda e: self._toggle_fullscreen())
        root.bind("<q>", lambda e: self._safe_quit())
        for i in range(1, len(QR_PROFILES) + 1):
            root.bind(str(i), lambda e, idx=i-1: self._switch_profile(idx))
        root.bind("<g>", lambda e: self._switch_grid())
        root.bind("<G>", lambda e: self._switch_grid())
        root.bind("<r>", lambda e: self._start_retransmit())
        root.bind("<R>", lambda e: self._start_retransmit())
        root.bind("<s>", lambda e: self._toggle_sequential())
        root.bind("<S>", lambda e: self._toggle_sequential())
        root.protocol("WM_DELETE_WINDOW", root.destroy)

        # macOS
        if sys.platform == "darwin":
            try:
                self.root.lift()
                self.root.attributes("-topmost", True)
                self.root.after_idle(lambda: self.root.attributes("-topmost", False))
            except Exception:
                pass

        self._rebuild()

    # ── 编码 & 渲染 ──

    def _rebuild(self):
        """（重新）编码全部帧并预渲染 QR。切换档位时调用。"""
        self._retransmit_frames = []  # 退出补传模式
        # 网格模式：固定 v10 小码，多码并排
        grid_cols = QR_COLS
        grid_rows = QR_ROWS
        grid_n = grid_cols * grid_rows
        use_grid = grid_n > 1

        if use_grid:
            bs = GRID_CHUNK
            scan_delay = GRID_MS
            module_px = GRID_PX
            name = f"{grid_cols}×{grid_rows}网格 v10"
        else:
            name, chunk_size, scan_delay, module_px = QR_PROFILES[self._profile_idx]
            bs = chunk_size

        k = max(1, (len(self._blob) + bs - 1) // bs)
        session_id = random.randint(1, 0xFFFF)
        encoder = LTEncoder(self._blob, bs, session_id)
        self._encoder = encoder
        if self._sequential:
            pool_size = k  # 顺序模式：只发 K 个原始块
            name += " 顺序"
        else:
            pool_size = max(32, int(k * POOL_FACTOR) + 16)

        print(f"\n--- 档位: {name} ---")
        print(f"K={k}  blockLen={bs}  pool={pool_size}  {scan_delay}ms/帧")
        if use_grid:
            print(f"网格: {grid_cols}×{grid_rows} = {grid_n} 码/帧  ≈ {bs * grid_n}B/帧")

        # 生成加密帧
        raw_frames = []
        for seq in range(pool_size):
            payload = encoder.encode(seq)
            header = struct.pack(">BHIHHII",
                MAGIC, session_id, seq & 0xFFFFFFFF,
                k, bs, len(self._blob), self._file_hash4 & 0xFFFFFFFF)
            cipher = AES.new(KEY, AES.MODE_CBC, IV)
            ct = cipher.encrypt(pad(header + payload, AES.block_size))
            raw_frames.append(base64.b64encode(ct))  # base64 → 手机端用 stringValue 直接取

        # 统一 QR version（只探首帧）
        probe = qrcode.QRCode(error_correction=ECC, border=QR_BORDER, box_size=1)
        probe.add_data(raw_frames[0])
        probe.make(fit=True)
        max_ver = probe.version
        modules = 17 + 4 * max_ver
        single_px = (modules + 2 * QR_BORDER) * module_px

        if use_grid:
            win_w = single_px * grid_cols + 20
            win_h = single_px * grid_rows + 40
            # 不超出屏幕
            sw = self.root.winfo_screenwidth()
            sh = self.root.winfo_screenheight()
            if win_w > sw or win_h > sh:
                scale = min(sw / win_w, sh / win_h)
                win_w = int(win_w * scale)
                win_h = int(win_h * scale)
            self.root.geometry(f"{win_w}x{win_h}")
        else:
            self.root.geometry(f"{single_px + 40}x{single_px + 70}")

        print(f"QR v{max_ver} {modules}×{modules}模块 {single_px}×{single_px}px  预渲染…")

        # 预渲染：存 PIL Image（网格用），PhotoImage（单码用）
        from PIL import ImageTk
        self._pil_images = []
        photos = []
        for i, data in enumerate(raw_frames):
            img = make_qr_image(data, max_ver, module_px)
            self._pil_images.append(img)
            if not use_grid:
                photos.append(ImageTk.PhotoImage(img))

        if use_grid:
            self._qr_w, self._qr_h = single_px, single_px
            # 预建空白底图模板
            self._grid_bg = Image.new('RGB', (single_px * grid_cols, single_px * grid_rows), 'white')

        self._use_grid = use_grid
        self._grid_cols = grid_cols
        self._grid_rows = grid_rows
        self._grid_n = grid_n
        self._name = name
        self._scan_delay = scan_delay
        self._session_id = session_id
        self._k = k
        self._bs = bs
        self._modules = modules
        self._max_ver = max_ver
        self._pool_size = pool_size
        self._photos = photos
        self._order = list(range(pool_size))
        self._shown = 0

        est = k * 1.15 / (1000.0 / scan_delay) / (grid_n if use_grid else 1)
        print(f"30fps 手机检测 ≈ {est:.0f}s 收齐  |  Esc=退出  1-{len(QR_PROFILES)}=切单码档位")
        self._start_ticking()

    def _start_ticking(self):
        if self._tick_id is not None:
            self.root.after_cancel(self._tick_id)
        self.root.after_idle(lambda: self._tick(0))

    # ── 档位切换 ──

    def _switch_profile(self, idx):
        # 单码档位：关闭网格模式
        global QR_COLS, QR_ROWS
        QR_COLS = 1
        QR_ROWS = 1
        if idx == self._profile_idx and not self._use_grid:
            return
        self._profile_idx = idx
        if self._tick_id is not None:
            self.root.after_cancel(self._tick_id)
            self._tick_id = None
        self.info.configure(text=f"切换档位中… 请稍候")
        self.qr_label.configure(image="")
        self.root.update()
        self.root.after(10, self._rebuild)

    def _switch_grid(self):
        """切换到多码网格模式。"""
        global QR_COLS, QR_ROWS
        if QR_COLS > 1 and QR_ROWS > 1 and self._use_grid:
            return  # 已经在网格模式
        QR_COLS = 2
        QR_ROWS = 2
        if self._tick_id is not None:
            self.root.after_cancel(self._tick_id)
            self._tick_id = None
        self.info.configure(text=f"切换至多码网格…")

    def _exit_retransmit(self):
        """退出定向补传模式，恢复正常轮播。"""
        self._retransmit_frames = []
        self.info.configure(text=f"已退出补传，恢复正常轮播")
        print("已退出定向补传模式")

    def _toggle_sequential(self):
        """切换顺序模式 / LT 喷泉模式。"""
        self._sequential = not self._sequential
        mode = "顺序" if self._sequential else "LT 喷泉"
        print(f"\n切换到: {mode} 模式（重新编码…）")
        if self._tick_id is not None:
            self.root.after_cancel(self._tick_id)
            self._tick_id = None
        self.info.configure(text=f"切换至 {mode}…")
        self.qr_label.configure(image="")
        self.root.update()
        self.root.after(10, self._rebuild)

    def _safe_quit(self):
        """安全退出，避免 macOS Tkinter destroy 卡死。"""
        sys.stdout.write("\033[?25h")  # 恢复光标
        self.root.quit()
        self.root.destroy()
        self.qr_label.configure(image="")
        self.root.update()
        self.root.after(10, self._rebuild)

    def _start_retransmit(self):
        """定向补传模式：输入缺失块号，只发那些块。"""
        from tkinter import simpledialog
        ids_str = simpledialog.askstring(
            "定向补传", "输入缺失的块号（逗号分隔）:", parent=self.root)
        if not ids_str:
            return
        try:
            indices = sorted(set(
                int(x.strip()) for x in ids_str.split(",") if x.strip().isdigit()
            ))
        except ValueError:
            return
        if not indices:
            return

        # 为每个缺失块生成系统帧（直接取源块，度=1）
        self._retransmit_frames = []
        for blk_idx in indices:
            if blk_idx < self._k:
                payload = self._encoder.encode(blk_idx)  # seq < k → 系统块
                header = struct.pack(">BHIHHII",
                    MAGIC, self._session_id, blk_idx & 0xFFFFFFFF,
                    self._k, self._bs, len(self._blob), self._file_hash4 & 0xFFFFFFFF)
                cipher = AES.new(KEY, AES.MODE_CBC, IV)
                ct = cipher.encrypt(pad(header + payload, AES.block_size))
                b64 = base64.b64encode(ct)
                # 渲染 QR
                from PIL import ImageTk
                probe = qrcode.QRCode(error_correction=ECC, border=QR_BORDER, box_size=1)
                probe.add_data(b64)
                probe.make(fit=True)
                img = make_qr_image(b64, probe.version, GRID_PX if self._use_grid else QR_PROFILES[self._profile_idx][3])
                self._retransmit_frames.append(ImageTk.PhotoImage(img))

        if not self._retransmit_frames:
            return

        self._retransmit_idx = 0
        self.info.configure(
            text=f"🎯 定向补传 {len(indices)} 个块: {indices[:10]}{'…' if len(indices) > 10 else ''}  |  对准手机  |  Esc/任意键退出补传")
        if self._tick_id is not None:
            self.root.after_cancel(self._tick_id)
        self._start_ticking()

    # ── 显示 ──

    def _toggle_fullscreen(self):
        try:
            cur = self.root.attributes("-fullscreen")
            self.root.attributes("-fullscreen", not cur)
        except Exception:
            pass

    def _tick(self, _unused=0):
        if not self.root.winfo_exists(): return

        # 定向补传模式
        if self._retransmit_frames:
            photo = self._retransmit_frames[self._retransmit_idx]
            self._retransmit_idx = (self._retransmit_idx + 1) % len(self._retransmit_frames)
            self.qr_label.configure(image=photo)
            self.qr_label.image = photo
            self._tick_id = self.root.after(self._scan_delay, lambda: self._tick(0))
            return

        random.shuffle(self._order)

        if self._use_grid:
            # 网格模式：取 N 帧拼成一张图
            from PIL import ImageTk
            tiled = self._grid_bg.copy()
            for i in range(self._grid_n):
                idx = self._order[i % self._pool_size]
                r, c = divmod(i, self._grid_cols)
                tiled.paste(self._pil_images[idx],
                            (c * self._qr_w, r * self._qr_h))
            photo = ImageTk.PhotoImage(tiled)
            self.qr_label.configure(image=photo)
            self.qr_label.image = photo
            self._shown += self._grid_n
        else:
            idx = self._order[0]
            self._shown += 1
            self.qr_label.configure(image=self._photos[idx])
            self.qr_label.image = self._photos[idx]

        profiles_str = "  ".join(
            f"[{i+1}]{QR_PROFILES[i][0]}" if i != self._profile_idx
            else f"▶{QR_PROFILES[i][0]}◀"
            for i in range(len(QR_PROFILES))
        )
        grid_str = f" {self._grid_cols}×{self._grid_rows}码" if self._use_grid else ""
        seq_str = " 顺序" if self._sequential else ""
        self.info.configure(
            text=f"#{self._shown}{grid_str}{seq_str}  {self._name}  K={self._k}  "
                 f"{self._pool_size}帧  v{self._max_ver}  "
                 f"session:0x{self._session_id:04X}  MD5:{self._full_md5[:8]}…  "
                 f"|  {profiles_str}"
        )

        self._tick_id = self.root.after(self._scan_delay, lambda: self._tick(0))


# ═══════════════════════════════════════════════════════════
# 主入口
# ═══════════════════════════════════════════════════════════

def main():
    if len(KEY) != 32: sys.exit(f"KEY 需 32 字节，当前 {len(KEY)}")
    if len(IV) != 16: sys.exit(f"IV 需 16 字节，当前 {len(IV)}")

    print("打包 tar.gz…")
    blob = build_targz(SRC_FOLDER)
    full_md5 = hashlib.md5(blob).hexdigest()
    print(f"文件: {len(blob):,} B  MD5: {full_md5}")

    root = tk.Tk()
    try:
        app = QRSenderApp(root, blob, full_md5)
        root.update()
        root.mainloop()
    except KeyboardInterrupt:
        pass
    finally:
        try:
            root.destroy()
        except Exception:
            pass


if __name__ == "__main__":
    main()
