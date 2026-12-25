#!/usr/bin/env python3
"""兼容入口：实际实现在 sendcore/ 包内，直接运行 sendcore 亦可。

用法：python3 qr_window.py [选项]  等价于  python3 -m sendcore [选项]
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from sendcore.main import main

if __name__ == "__main__":
    main()
