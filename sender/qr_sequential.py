#!/usr/bin/env python3
"""
顺序 QR 发送端 — 纯顺序 + 定向补传
=====================================
无喷泉码：K 个原始块按序轮播，手机漏了哪些就按 r 定向补传。

用法：python3 qr_sequential.py
  s    切换顺序/随机轮播
  r    输入缺失块号定向补传
  1-5  切换 QR 档位
  Esc  退出
"""

import base64, io, os, sys, math, random, struct, hashlib, tarfile
import tkinter as tk
from tkinter import simpledialog

import qrcode
from qrcode.constants import ERROR_CORRECT_L
from Crypto.Cipher import AES
from Crypto.Util.Padding import pad
from PIL import Image, ImageTk

# ═══════════════════════════════════════════════════════════
# 配置
# ═══════════════════════════════════════════════════════════
KEY          = b"0123456789abcdef0123456789abcdef"
IV           = b"abcdef9876543210"
SRC_FOLDER   = os.path.join(os.path.dirname(__file__), "test500k")
ECC          = ERROR_CORRECT_L
QR_BORDER    = 1
MAGIC        = 0xA3

# QR 档位
QR_PROFILES = [
    ("v5  微型",     70,  33, 10),
    ("v10 小型",    240,  33,  7),
    ("v18 中型",    620,  40,  5),
    ("v27 大型",   1400,  80,  4),
    ("v40 极限",   2800,  33,  4),
]
DEFAULT_PROFILE = 3  # v27 (1400B, K≈500)

# ═══════════════════════════════════════════════════════════
# 工具函数
# ═══════════════════════════════════════════════════════════

def build_targz(src):
    if not os.path.isdir(src): sys.exit(f"文件夹不存在: {src}")
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz", compresslevel=9) as tar:
        base = os.path.basename(os.path.normpath(src)) or "root"
        tar.add(src, arcname=base, recursive=True)
    return buf.getvalue()

def make_qr_image(data_bytes, force_version, module_px):
    qr = qrcode.QRCode(version=force_version, error_correction=ECC,
                       border=QR_BORDER, box_size=1)
    qr.add_data(data_bytes)
    qr.make(fit=(force_version is None))
    img = qr.make_image(fill_color="black", back_color="white").convert("RGB")
    if module_px > 1:
        w, h = img.size
        img = img.resize((w * module_px, h * module_px), Image.NEAREST)
    return img

# ═══════════════════════════════════════════════════════════
# 发送器
# ═══════════════════════════════════════════════════════════

class SeqSender:
    def __init__(self, root, blob, full_md5):
        self.root = root
        self.root.configure(bg="black")
        self._blob = blob
        self._md5 = full_md5
        self._hash4 = int.from_bytes(hashlib.md5(blob).digest()[:4], "big")
        self._profile_idx = DEFAULT_PROFILE
        self._tick_id = None
        self._retransmit = []     # 补传块号列表
        self._retransmit_photos = []  # 补传 QR 图
        self._rtx_idx = 0
        self._shuffle = False     # 顺序轮播（s 键切换随机）

        # UI
        self.info = tk.Label(root, fg="#8cf", bg="black", font=("Menlo", 12))
        self.info.pack(pady=(8, 0))
        self.qr_label = tk.Label(root, bg="white")
        self.qr_label.pack(expand=True, fill="both", padx=10, pady=5)

        # 按键
        root.bind("<Escape>", lambda e: self._safe_quit())
        root.bind("<q>", lambda e: self._safe_quit())
        root.bind("<r>", lambda e: self._start_retransmit())
        root.bind("<s>", lambda e: self._toggle_shuffle())
        for i in range(1, len(QR_PROFILES) + 1):
            root.bind(str(i), lambda e, idx=i-1: self._switch_profile(idx))
        root.protocol("WM_DELETE_WINDOW", lambda: self._safe_quit())

        if sys.platform == "darwin":
            try:
                self.root.lift()
                self.root.attributes("-topmost", True)
                self.root.after_idle(lambda: self.root.attributes("-topmost", False))
            except Exception: pass

        self._rebuild()

    # ── 重建 ──

    def _rebuild(self):
        self._retransmit = []; self._retransmit_photos = []
        name, chunk, delay, px = QR_PROFILES[self._profile_idx]
        bs = chunk

        # 切片
        k = max(1, (len(self._blob) + bs - 1) // bs)
        pad_len = k * bs - len(self._blob)
        padded = self._blob + b"\x00" * pad_len
        blocks = [padded[i*bs:(i+1)*bs] for i in range(k)]

        session_id = random.randint(1, 0xFFFF)

        print(f"\n--- {name} 顺序 ---")
        print(f"K={k}  blockLen={bs}  {delay}ms/帧  模式={'随机' if self._shuffle else '顺序'}")

        # 生成 K 帧（每帧 = 一个原始块，seq = 块号）
        raw_frames = []
        for seq in range(k):
            header = struct.pack(">BHIHHII",
                MAGIC, session_id, seq & 0xFFFFFFFF,
                k, bs, len(self._blob), self._hash4 & 0xFFFFFFFF)
            cipher = AES.new(KEY, AES.MODE_CBC, IV)
            ct = cipher.encrypt(pad(header + blocks[seq], AES.block_size))
            raw_frames.append(base64.b64encode(ct))

        # QR version
        probe = qrcode.QRCode(error_correction=ECC, border=QR_BORDER, box_size=1)
        probe.add_data(raw_frames[0])
        probe.make(fit=True)
        max_ver = probe.version
        single_px = (17 + 4 * max_ver + 2 * QR_BORDER) * px
        self.root.geometry(f"{single_px + 40}x{single_px + 70}")
        print(f"QR v{max_ver} {single_px}×{single_px}px  渲染 {k} 帧…")

        # 预渲染
        photos = []
        for i, data in enumerate(raw_frames):
            img = make_qr_image(data, max_ver, px)
            photos.append(ImageTk.PhotoImage(img))
            if (i + 1) % 100 == 0:
                self.info.configure(text=f"渲染… {i+1}/{k}"); self.root.update()

        self._k = k; self._bs = bs; self._session_id = session_id
        self._max_ver = max_ver; self._scan_delay = delay
        self._photos = photos; self._order = list(range(k))
        self._name = name; self._shown = 0

        est = k / (1000.0 / delay)
        print(f"预估 {est:.0f}s 收齐  |  s=顺序/随机  r=补传  Esc=退出")
        self._start_ticking()

    def _start_ticking(self):
        if self._tick_id is not None:
            self.root.after_cancel(self._tick_id)
        self.root.after_idle(lambda: self._tick(0))

    # ── 档位切换 ──

    def _switch_profile(self, idx):
        if idx == self._profile_idx: return
        self._profile_idx = idx
        if self._tick_id is not None:
            self.root.after_cancel(self._tick_id); self._tick_id = None
        self.info.configure(text="切换档位…"); self.qr_label.configure(image="")
        self.root.update(); self.root.after(10, self._rebuild)

    # ── 顺序/随机 ──

    def _toggle_shuffle(self):
        self._shuffle = not self._shuffle
        m = "随机" if self._shuffle else "顺序"
        self.info.configure(text=f"轮播模式: {m}"); print(f"轮播: {m}")

    # ── 定向补传 ──

    def _start_retransmit(self):
        ids_str = simpledialog.askstring(
            "定向补传",
            "单个数字=从此开始到末尾\n逗号分隔=指定块号列表\n例如: 450  或  42,128,301",
            parent=self.root)
        if not ids_str: return

        s = ids_str.strip()
        if "," in s:
            try:
                idxs = sorted(set(int(x.strip()) for x in s.split(",") if x.strip().isdigit()))
            except ValueError: return
        elif s.isdigit():
            idxs = list(range(int(s), self._k))
        else:
            return
        idxs = [i for i in idxs if i < self._k]
        if not idxs: return

        self.info.configure(text=f"生成 {len(idxs)} 个补传 QR…")
        self.root.update()  # 刷新 UI
        # 用 after 异步生成，避免卡死
        self.root.after(10, lambda: self._gen_retransmit(idxs))

    def _gen_retransmit(self, idxs):
        px = QR_PROFILES[self._profile_idx][3]
        photos = []
        for i, blk in enumerate(idxs):
            header = struct.pack(">BHIHHII",
                MAGIC, self._session_id, blk & 0xFFFFFFFF,
                self._k, self._bs, len(self._blob), self._hash4 & 0xFFFFFFFF)
            bs_bytes = self._get_block(blk)
            cipher = AES.new(KEY, AES.MODE_CBC, IV)
            ct = cipher.encrypt(pad(header + bs_bytes, AES.block_size))
            b64 = base64.b64encode(ct)
            probe = qrcode.QRCode(error_correction=ECC, border=QR_BORDER, box_size=1)
            probe.add_data(b64); probe.make(fit=True)
            img = make_qr_image(b64, probe.version, px)
            photos.append(ImageTk.PhotoImage(img))
            if (i + 1) % 20 == 0:
                self.info.configure(text=f"生成补传 QR… {i+1}/{len(idxs)}")
                self.root.update()

        self._retransmit_photos = photos
        self._retransmit = idxs; self._rtx_idx = 0
        self.info.configure(text=f"🎯 补传 {len(idxs)} 块: [{idxs[0]}..{idxs[-1]}]  |  Esc=退出补传")
        print(f"定向补传: {idxs[0]}..{idxs[-1]} ({len(idxs)} 块)")

    def _get_block(self, idx):
        bs = self._bs
        start = idx * bs
        end = min(start + bs, len(self._blob))
        raw = self._blob[start:end]
        if len(raw) < bs:
            raw = raw + b"\x00" * (bs - len(raw))
        return raw

    # ── 显示 ──

    def _tick(self, _unused=0):
        if not self.root.winfo_exists(): return

        # 补传模式
        if self._retransmit_photos:
            p = self._retransmit_photos[self._rtx_idx]
            self._rtx_idx = (self._rtx_idx + 1) % len(self._retransmit_photos)
            self.qr_label.configure(image=p); self.qr_label.image = p
            self._tick_id = self.root.after(self._scan_delay, lambda: self._tick(0))
            return

        # 正常轮播
        if self._shuffle:
            random.shuffle(self._order)
        idx = self._order[0] if self._shuffle else self._order[self._shown % self._k]
        self._shown += 1

        self.qr_label.configure(image=self._photos[idx]); self.qr_label.image = self._photos[idx]

        profiles_str = "  ".join(
            f"[{i+1}]{QR_PROFILES[i][0]}" if i != self._profile_idx
            else f"▶{QR_PROFILES[i][0]}◀"
            for i in range(len(QR_PROFILES))
        )
        mode_str = "随机" if self._shuffle else "顺序"
        self.info.configure(
            text=f"#{self._shown} [{mode_str}]  {self._name}  K={self._k}  "
                 f"v{self._max_ver}  session:{self._session_id:#06x}  MD5:{self._md5[:8]}…  "
                 f"|  {profiles_str}"
        )
        self._tick_id = self.root.after(self._scan_delay, lambda: self._tick(0))

    def _safe_quit(self):
        # 补传模式下 Esc 退出补传
        if self._retransmit_photos:
            self._retransmit_photos = []; self._retransmit = []
            self.info.configure(text="已退出补传")
            print("已退出补传"); return
        sys.stdout.write("\033[?25h")
        self.root.quit(); self.root.destroy()

# ═══════════════════════════════════════════════════════════
# 入口
# ═══════════════════════════════════════════════════════════

def main():
    if len(KEY) != 32: sys.exit(f"KEY 需 32 字节")
    if len(IV) != 16: sys.exit(f"IV 需 16 字节")
    print("打包 tar.gz…")
    blob = build_targz(SRC_FOLDER)
    md5 = hashlib.md5(blob).hexdigest()
    print(f"文件: {len(blob):,} B  MD5: {md5}")
    root = tk.Tk()
    try:
        app = SeqSender(root, blob, md5)
        root.update(); root.mainloop()
    except KeyboardInterrupt: pass
    finally:
        try: root.destroy()
        except Exception: pass

if __name__ == "__main__":
    main()
