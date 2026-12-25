"""Tkinter 窗口界面：只负责显示与交互，核心逻辑全部来自 sendcore。"""

import hashlib
import random
import sys
import tkinter as tk

from collections import OrderedDict

from PIL import Image, ImageTk

from . import config
from .codec import build_targz, file_hash4, make_frame, make_qr_image, probe_version
from .lt import LTEncoder


class QRSenderApp:
    def __init__(self, root, blob, full_md5):
        self.root = root
        self.root.configure(bg="black")
        self._blob = blob
        self._full_md5 = full_md5
        self._hash4 = file_hash4(blob)
        self._profile_idx = config.DEFAULT_PROFILE
        self._tick_id = None
        self._retransmit_frames = []
        self._encoder = None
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
        for i in range(1, len(config.QR_PROFILES) + 1):
            root.bind(str(i), lambda e, idx=i - 1: self._switch_profile(idx))
        root.bind("<g>", lambda e: self._switch_grid())
        root.bind("<G>", lambda e: self._switch_grid())
        root.bind("<r>", lambda e: self._start_retransmit())
        root.bind("<R>", lambda e: self._start_retransmit())
        root.bind("<s>", lambda e: self._toggle_sequential())
        root.bind("<S>", lambda e: self._toggle_sequential())
        root.protocol("WM_DELETE_WINDOW", root.destroy)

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
        global _grid_cols, _grid_rows
        self._retransmit_frames = []

        grid_n = _grid_cols * _grid_rows
        use_grid = grid_n > 1
        if use_grid:
            bs, scan_delay, module_px = config.GRID_CHUNK, config.GRID_MS, config.GRID_PX
            name = f"{_grid_cols}×{_grid_rows}网格 v10"
        else:
            name, bs, scan_delay, module_px = config.QR_PROFILES[self._profile_idx]

        k = max(1, (len(self._blob) + bs - 1) // bs)
        session_id = random.randint(1, 0xFFFF)
        encoder = LTEncoder(self._blob, bs, session_id)
        self._encoder = encoder
        if self._sequential:
            pool_size = k
            name += " 顺序"
        else:
            pool_size = max(32, int(k * config.POOL_FACTOR) + 16)

        print(f"\n--- 档位: {name} ---")
        print(f"K={k}  blockLen={bs}  pool={pool_size}  {scan_delay}ms/帧")
        if use_grid:
            print(f"网格: {_grid_cols}×{_grid_rows} = {grid_n} 码/帧  ≈ {bs * grid_n}B/帧")

        first = make_frame(encoder, 0, len(self._blob), session_id, self._hash4, config.KEY, config.IV)
        max_ver = probe_version(first)
        modules = 17 + 4 * max_ver
        single_px = (modules + 2 * config.QR_BORDER) * module_px

        if use_grid:
            win_w = single_px * _grid_cols + 20
            win_h = single_px * _grid_rows + 40
            sw, sh = self.root.winfo_screenwidth(), self.root.winfo_screenheight()
            if win_w > sw or win_h > sh:
                scale = min(sw / win_w, sh / win_h)
                win_w, win_h = int(win_w * scale), int(win_h * scale)
            self.root.geometry(f"{win_w}x{win_h}")
        else:
            self.root.geometry(f"{single_px + 40}x{single_px + 70}")

        print(f"QR v{max_ver} {modules}×{modules}模块 {single_px}×{single_px}px  按需渲染（即时出码）")

        self._img_cache = OrderedDict()   # seq -> PIL.Image，LRU 缓存
        self._cache_limit = 160
        self._cur_seq = -1
        self._cur_photo = None
        self._module_px = module_px
        if use_grid:
            self._qr_w, self._qr_h = single_px, single_px
            self._grid_bg = Image.new('RGB', (single_px * _grid_cols, single_px * _grid_rows), 'white')

        self._use_grid = use_grid
        self._grid_cols, self._grid_rows = _grid_cols, _grid_rows
        self._grid_n = grid_n
        self._name = name
        self._scan_delay = scan_delay
        self._session_id = session_id
        self._k = k
        self._bs = bs
        self._modules = modules
        self._max_ver = max_ver
        self._pool_size = pool_size
        self._photos = None
        self._order = list(range(pool_size))
        self._shown = 0

        # 按需渲染后有效帧间隔 = max(刷新间隔, 单帧渲染耗时)
        eff_ms = max(scan_delay, 115.0)
        est = k * 1.8 / (1000.0 / eff_ms) / (grid_n if use_grid else 1)
        print(f"手机检测 ≈ {est:.0f}s 收齐  |  Esc=退出  1-{len(config.QR_PROFILES)}=切单码档位")
        self._start_ticking()

    def _frame_image(self, seq):
        """按需生成并缓存单帧 QR 图（首次显示该帧时才渲染）。"""
        img = self._img_cache.get(seq)
        if img is not None:
            self._img_cache.move_to_end(seq)
            return img
        b64 = make_frame(self._encoder, seq, len(self._blob), self._session_id,
                         self._hash4, config.KEY, config.IV)
        img = make_qr_image(b64, self._max_ver, self._module_px)
        self._img_cache[seq] = img
        if len(self._img_cache) > self._cache_limit:
            self._img_cache.popitem(last=False)
        return img

    def _start_ticking(self):
        if self._tick_id is not None:
            self.root.after_cancel(self._tick_id)
        self.root.after_idle(lambda: self._tick(0))

    # ── 档位切换 ──

    def _switch_profile(self, idx):
        global _grid_cols, _grid_rows
        _grid_cols, _grid_rows = 1, 1
        if idx == self._profile_idx and not self._use_grid:
            return
        self._profile_idx = idx
        if self._tick_id is not None:
            self.root.after_cancel(self._tick_id)
            self._tick_id = None
        self.info.configure(text="切换档位中… 请稍候")
        self.qr_label.configure(image="")
        self.root.update()
        self.root.after(10, self._rebuild)

    def _switch_grid(self):
        global _grid_cols, _grid_rows
        if _grid_cols > 1 and _grid_rows > 1 and self._use_grid:
            return
        _grid_cols, _grid_rows = 2, 2
        if self._tick_id is not None:
            self.root.after_cancel(self._tick_id)
            self._tick_id = None
        self.info.configure(text="切换至多码网格…")
        self.root.after(10, self._rebuild)

    def _exit_retransmit(self):
        self._retransmit_frames = []
        self.info.configure(text="已退出补传，恢复正常轮播")
        print("已退出定向补传模式")

    def _toggle_sequential(self):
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
        sys.stdout.write("\033[?25h")
        self.root.quit()
        self.root.destroy()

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

        px = config.GRID_PX if self._use_grid else config.QR_PROFILES[self._profile_idx][3]
        self._retransmit_frames = []
        for blk_idx in indices:
            if blk_idx < self._k:
                b64 = make_frame(
                    self._encoder, blk_idx, len(self._blob),
                    self._session_id, self._hash4, config.KEY, config.IV)
                img = make_qr_image(b64, probe_version(b64), px)
                self._retransmit_frames.append(ImageTk.PhotoImage(img))

        if not self._retransmit_frames:
            return

        self._retransmit_idx = 0
        self.info.configure(
            text=f"🎯 定向补传 {len(indices)} 个块: {indices[:10]}{'…' if len(indices) > 10 else ''}"
                 "  |  对准手机  |  Esc/任意键退出补传")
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
        if not self.root.winfo_exists():
            return
        import time as _time
        _t0 = _time.perf_counter()

        if self._retransmit_frames:
            photo = self._retransmit_frames[self._retransmit_idx]
            self._retransmit_idx = (self._retransmit_idx + 1) % len(self._retransmit_frames)
            self.qr_label.configure(image=photo)
            self.qr_label.image = photo
            self._tick_id = self.root.after(self._scan_delay, lambda: self._tick(0))
            return

        random.shuffle(self._order)

        if self._use_grid:
            tiled = self._grid_bg.copy()
            for i in range(self._grid_n):
                idx = self._order[i % self._pool_size]
                r, c = divmod(i, self._grid_cols)
                tiled.paste(self._frame_image(idx), (c * self._qr_w, r * self._qr_h))
            photo = ImageTk.PhotoImage(tiled)
            self.qr_label.configure(image=photo)
            self.qr_label.image = photo
            self._shown += self._grid_n
        else:
            idx = self._order[0]
            self._shown += 1
            if idx != self._cur_seq or self._cur_photo is None:
                self._cur_photo = ImageTk.PhotoImage(self._frame_image(idx))
                self._cur_seq = idx
            self.qr_label.configure(image=self._cur_photo)
            self.qr_label.image = self._cur_photo

        profiles_str = "  ".join(
            f"[{i+1}]{config.QR_PROFILES[i][0]}" if i != self._profile_idx
            else f"▶{config.QR_PROFILES[i][0]}◀"
            for i in range(len(config.QR_PROFILES))
        )
        grid_str = f" {self._grid_cols}×{self._grid_rows}码" if self._use_grid else ""
        seq_str = " 顺序" if self._sequential else ""
        self.info.configure(
            text=f"#{self._shown}{grid_str}{seq_str}  {self._name}  K={self._k}  "
                 f"{self._pool_size}帧  v{self._max_ver}  "
                 f"session:0x{self._session_id:04X}  MD5:{self._full_md5[:8]}…  "
                 f"|  {profiles_str}"
        )
        # 渲染耗时可计入帧间隔：本帧渲染花了 t ms，则只再等 (scan_delay - t) ms
        spent = (_time.perf_counter() - _t0) * 1000.0
        delay_ms = max(2, int(self._scan_delay - spent))
        self._tick_id = self.root.after(delay_ms, lambda: self._tick(0))


# 网格模式状态（由 g 键切换）
_grid_cols, _grid_rows = config.QR_COLS, config.QR_ROWS


def run_window(blob):
    """给定打包后的字节流，启动 Tkinter 轮播窗口。"""
    import tkinter as tk
    full_md5 = hashlib.md5(blob).hexdigest()
    print(f"文件: {len(blob):,} B  MD5: {full_md5}")
    root = tk.Tk()
    try:
        QRSenderApp(root, blob, full_md5)
        root.update()
        root.mainloop()
    except KeyboardInterrupt:
        pass
    finally:
        try:
            root.destroy()
        except Exception:
            pass
