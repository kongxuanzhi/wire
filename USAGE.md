# 空气隔离二维码加密文件传输系统

隔离服务器（无外网/无 WiFi/无 U 盘）→ iPhone 的离线文件转移方案：
服务器终端轮播加密 ASCII 二维码，iPhone 相机连续扫码、解密、重建目录。

```
wirelesstrans/
├── sender/                 发送端（PC/服务器，纯终端 Python）
│   ├── qr_sender.py        单文件主程序（内存 tar.gz + AES-256-CBC + 分片 + 二维码轮播）
│   ├── DEPLOY.md           离线部署 / 依赖安装说明
│   └── sample/             演示用示例文件夹
└── receiver/               接收端（iPhone，Flutter）
    ├── lib/
    │   ├── main.dart           UI：密钥配置 / 扫码 / 进度 / 结果预览 / 导出
    │   ├── crypto_service.dart AES 解密 + MD5 + tar.gz 解压（与 Python 对齐）
    │   ├── receiver_store.dart 分片缓存 / 持久化续传 / 重建 / 打包导出
    │   └── settings_service.dart  KEY/IV 本地持久化
    └── test/crossend_test.dart 两端协议对齐测试（用 Python 真实密文验证）
```

## 一、两端统一参数（必须完全一致，否则无法互通）

| 项 | 要求 | 发送端位置 | 接收端位置 |
|----|------|-----------|-----------|
| AES 算法 | AES-256-CBC + PKCS7 | 固定 | 固定 |
| KEY | 32 字节字符串 | `qr_sender.py` 顶部 `KEY` | App「密钥配置」页 |
| IV | 16 字节字符串 | `qr_sender.py` 顶部 `IV` | App「密钥配置」页 |
| 编码链 | 二进制帧→AES→Base64（单层） | 固定 | 固定 |
| 报文格式 | 精简二进制帧（见下，5字节头） | 固定 | 固定 |
| 校验 | tar.gz 内置 CRC32（解压即校验） | 固定 | 固定 |
| 压缩 | tar.gz | 固定 | 固定 |

报文明文帧格式（AES 加密前，精简 5 字节头——去掉 md5 以尽量缩小二维码，可达 Version4/37×37）：
```text
[0]     MAGIC 0xA1              标识本协议
[1:3]   total  uint16 大端      总分片数
[3:5]   index  uint16 大端      当前分片序号(从0起)
[5:]    chunk  原始分片二进制
```
加密链：`帧 → AES-256-CBC(PKCS7) → Base64 → 二维码`。
完整性：接收端拼接全部分片后解压 tar.gz，gzip 内置 CRC32 自动校验，解压成功即无损。
播放：发送端每圈随机打乱分片顺序，减少漏帧后“为最后几片等一整圈”。

## 二、发送端使用（服务器）

1. 离线安装依赖：见 [sender/DEPLOY.md](sender/DEPLOY.md)（`qrcode`、`pycryptodome`，支持 whl 离线安装）。
2. 编辑 `sender/qr_sender.py` 顶部：`KEY`、`IV`、`SRC_FOLDER`、`CHUNK_SIZE`、`SCAN_DELAY`。
3. 运行：
   ```bash
   python3 sender/qr_sender.py
   ```
   程序会内存打包 → 分片加密 → 预生成全部二维码 → 无限轮播。`Ctrl+C` 退出。
4. 终端建议：等宽字体、深色背景、字号调小，保证整张二维码不换行完整显示。

## 三、接收端使用（iPhone）

### 构建安装
```bash
cd receiver
flutter pub get
# 真机安装（需 Apple 开发者签名，在 Xcode 里配置 Team）
flutter run --release        # 或 flutter build ipa
```

### 操作步骤
1. 打开 App →「配置 KEY / IV」，输入与服务器完全一致的 32 字节 KEY、16 字节 IV → 保存（本地持久化，下次免输）。
2. 「开始 / 继续扫码」→ 授予相机权限 → 手机对准服务器屏幕上的二维码。
3. 进度面板实时显示「已接收 X / 总 N 片」，支持乱序扫码、重复自动去重。
4. 集齐全部分片后自动：MD5 校验 → 解压还原目录 → 进入结果页。
   - 校验失败：不清空缓存，提示继续补扫缺失/损坏分片。
5. 结果页浏览还原的文件树 →「导出到『文件』App / 分享」（打包为 zip 分享保存）。
6. 中途退出 App 再打开会保留已接收分片（续传）；「清空缓存」可重新开始。

## 四、性能与调优

- 单张二维码识别 ≤0.5s；`SCAN_DELAY` 默认 0.35s，手机稳定对焦可降到 0.25s 提速。
- `CHUNK_SIZE` 权衡：越小二维码越稀疏越易识别但片数越多。默认 600B（≈Version29）。
  参考：450B≈V25、600B≈V29、900B≈V35。识别困难就调小。
- 5MB 以内目录，一轮完整轮播目标 ≤60s。

## 五、安全说明

- 二维码内仅为 AES 密文的 Base64，**不含任何明文路径、文件名、文件二进制**。
- 无 KEY/IV 第三方扫码无法还原任何内容。
- 接收端全程离线，不请求网络、不上传数据。
- KEY/IV 为预共享固定值，请通过安全带外渠道约定，切勿写入二维码或明文传输。

## 六、已验证

- ✅ 发送端流水线：目录→内存 tar.gz→分片→加密→ASCII 二维码（Version 自适应）。
- ✅ 两端协议对齐：`receiver/test/crossend_test.dart` 用 Python 生成的真实密文帧，在 Dart 侧
  解密→拼接→MD5 校验一致→tar.gz 解压出正确的多层目录与文件内容；错误密钥被拒绝。
  ```bash
  cd receiver && flutter test test/crossend_test.dart
  ```
- ✅ iOS 编译通过：`flutter build ios --simulator --debug`。

> 注：接收端二维码识别默认使用 `mobile_scanner`（底层 Google MLKit）。MLKit 在 Apple Silicon
> 的 iOS 26+ 模拟器缺少 arm64 切片（真机 iPhone 不受影响）。若需在新版模拟器调试，可改用
> `mobile_scanner` 的无 MLKit 变体或在 Intel 模拟器上运行。真机部署无此问题。
