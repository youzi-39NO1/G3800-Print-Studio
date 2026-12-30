#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="G3800 Print Studio"
APP_BUNDLE="$PROJECT_DIR/${APP_NAME}.app"
VERSION="1.0.0"
DMG_NAME="G3800-Print-Studio-v${VERSION}-Universal.dmg"
DMG_PATH="$PROJECT_DIR/dist/${DMG_NAME}"
STAGE_DIR="$PROJECT_DIR/.build/dmg_stage"

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "ERROR: '$APP_BUNDLE' not found. Run ./build_app.sh first."
  exit 1
fi

echo "==> [1/3] Preparing DMG staging folder..."
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR" "$PROJECT_DIR/dist"
rm -f "$DMG_PATH"

cp -R "$APP_BUNDLE" "$STAGE_DIR/"
ln -s /Applications "$STAGE_DIR/Applications"

cat > "$STAGE_DIR/首次打开必看.txt" << 'TXT'
==================================================
  G3800 Print Studio v1.0.0 (macOS 通用版)
  支持 Apple Silicon (M1–M4) & Intel Mac (macOS 13+)
==================================================

【安装方法】
1. 把「G3800 Print Studio.app」拖入右侧的「Applications（应用程序）」文件夹。
2. 从「应用程序」里打开它即可使用！

【如果首次打开提示「已损坏」或「无法验证开发者」】
因为本工具是开源免费自制软件，未使用 Apple 付费开发者证书公证，
通过浏览器/微信下载时 macOS 会自动加上隔离标记。

解决方法（任选其一）：
• 方法 A：把 App 拖进「应用程序」后，右键点击本磁盘里的
         「首次打开解除隔离.command」→ 选择「打开」即可自动放行并启动；
• 方法 B：打开终端输入以下命令后回车：
         xattr -cr "/Applications/G3800 Print Studio.app"
• 方法 C：系统设置 → 隐私与安全性 → 拉到底部点击「仍要打开」。

【前置要求】
• 请确保电脑已安装佳能官方 G3800 / G3000 基础 CUPS 打印驱动，
  并在系统「打印机与扫描仪」中已添加打印机（推荐 USB 直连）。
• 打开软件后如缺驱动或未添加队列，可在顶部菜单栏「打印机 → 检查打印环境…」查看引导。
• 推荐操作：打开软件后，在「双面打印」右侧检查器或「维护 → 系统」中启用
  「系统打印接管（虚拟双面打印机，无需密码）」。
  启用后，在 Word / WPS / 浏览器 / 预览按 ⌘P 并选择「G3800 双面打印」（或直接回车），
  即可将文档发送到本软件进行双面/单面打印（关闭主窗口后程序会在顶部菜单栏常驻待命）。
TXT

cat > "$STAGE_DIR/首次打开解除隔离.command" << 'CMD'
#!/bin/zsh
TARGET="/Applications/G3800 Print Studio.app"
if [[ ! -d "$TARGET" ]]; then
  echo "请先把「G3800 Print Studio.app」拖入「应用程序 (/Applications)」文件夹后再运行此脚本！"
  read -k 1 "?按任意键退出..."
  exit 1
fi
echo "正在移除下载隔离属性 (com.apple.quarantine)..."
xattr -cr "$TARGET"
echo "完成！正在启动 G3800 Print Studio..."
open "$TARGET"
CMD
chmod +x "$STAGE_DIR/首次打开解除隔离.command"

echo "==> [2/3] Creating compressed DMG: $DMG_PATH ..."
hdiutil create \
  -volname "G3800 Print Studio" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

echo "==> [3/3] Verifying mounted DMG contents, Universal binary & signature..."
MOUNT_DIR="$(mktemp -d /tmp/g3800_dmg_verify.XXXXXX)"
hdiutil attach -nobrowse -readonly -mountpoint "$MOUNT_DIR" "$DMG_PATH" >/dev/null
trap 'hdiutil detach "$MOUNT_DIR" -quiet || true; rmdir "$MOUNT_DIR" 2>/dev/null || true' EXIT

ls -la "$MOUNT_DIR"
lipo -info "$MOUNT_DIR/${APP_NAME}.app/Contents/MacOS/G3800PrintStudio"
codesign --verify --deep --strict "$MOUNT_DIR/${APP_NAME}.app"
echo "✅ DMG verification PASSED!"
ls -lh "$DMG_PATH"
