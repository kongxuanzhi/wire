#!/bin/bash
# receiver2 Xcode 项目创建脚本
# 用法: bash setup.sh
# 前提: Xcode 已安装

PROJECT="receiver2"
BUNDLE="com.airgap.receiver2"

echo "=== 创建 Xcode 项目: $PROJECT ==="

# 1. 创建项目目录
mkdir -p "$PROJECT"

# 2. 复制 Swift 源文件
cp Sources/App.swift "$PROJECT/"
cp Sources/ContentView.swift "$PROJECT/"
cp Sources/ScannerViewModel.swift "$PROJECT/"
cp Sources/CryptoService.swift "$PROJECT/"
cp Sources/FountainDecoder.swift "$PROJECT/"
cp Sources/ReceiverStore.swift "$PROJECT/"

# 3. 创建 Bridging Header (CommonCrypto)
cat > "$PROJECT/BridgingHeader.h" << 'EOF'
#import <CommonCrypto/CommonCrypto.h>
EOF

# 4. 创建 Info.plist (相机权限)
cat > "$PROJECT/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSCameraUsageDescription</key>
    <string>需要使用相机扫描二维码以接收文件</string>
</dict>
</plist>
EOF

echo ""
echo "=== 文件已就绪 ==="
echo ""
echo "请在 Xcode 中手动完成以下步骤:"
echo ""
echo "1. Xcode → File → New → Project → iOS → App"
echo "   - Product Name: $PROJECT"
echo "   - Interface: SwiftUI"
echo "   - Language: Swift"
echo "   - 保存到当前目录 ($PWD/$PROJECT)"
echo ""
echo "2. 在 Xcode 项目导航中:"
echo "   - 删除自动生成的 ContentView.swift"
echo "   - 右键项目 → Add Files to \"$PROJECT\" → 选中 Sources/ 下所有 .swift 文件"
echo ""
echo "3. 配置 Bridging Header:"
echo "   - 点击项目 → Build Settings → 搜索 'Bridging Header'"
echo "   - 设置: $PROJECT/BridgingHeader.h"
echo ""
echo "4. 添加 Info.plist 中的相机权限到项目 Info 标签"
echo ""
echo "5. Build & Run (⌘R)"
