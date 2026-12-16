#!/usr/bin/env bash
# macOS 生产打包：Swift 壳（release）+ 嵌入式 Python 后端，组装独立可分发的
# X-iTrader-Client.app。
#
#   Contents/MacOS/X-iTrader-Client   Swift 壳（CFBundleExecutable）
#   Contents/Resources/backend/       后端（code/ 源码 + 安装清单；运行时在包外）
#
# 后端放 Resources 而非 MacOS：codesign 把 MacOS/ 下的数据目录（*.dist-info、
# 非 Mach-O 可执行位文件）误判为未签名嵌套代码导致无法签名；Resources 只做
# 资源封印，可整体通过 ad-hoc 签名。
#
# 后端由 specs/build_backend.py 拼装，不再用 PyInstaller：src 需要以普通目录
# 外置，打包器的静态分析猜依赖历史上漏收过标准库模块。启动时后端 chdir 到数据根
# ~/.X-iTrader-Client（ITRADER_PACKAGED 分支），data/ 独立于 app 位置。
#
# 自运行时与依赖外置起，包内只有 code/ 与两份清单；Python 运行时与第三方依赖由
# 壳在首次启动时安装到标准共享位置（uv 的 python 目录 + 其 user site），因此
# 全量更新只替换本 .app，运行时与依赖天然不变。
#
# 用法: ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

# 清理旧位置残留：dist/ 曾是 PyInstaller 时代的产物中间目录，已并入 build/，
# 整目录移除避免遗留旧产物被误用（与服务端 build.sh 同一处理）
rm -rf dist

echo "==> swift build -c release"
(cd mac-swift && swift build -c release)
BIN_PATH="$(cd mac-swift && swift build -c release --show-bin-path)/iTrader"
[ -x "$BIN_PATH" ] || { echo "错误: 未找到编译产物 $BIN_PATH"; exit 1; }

echo "==> 拼装后端（嵌入式运行时 + uv 装依赖）"
# 拼装脚本只用标准库：本地优先用 .venv 的解释器，CI（没有 .venv）退回系统 python3
if [ -x ./.venv/bin/python ]; then
    PY_BUILD=./.venv/bin/python
else
    PY_BUILD=python3
fi
"$PY_BUILD" specs/build_backend.py --output build/backend
[ -d build/backend/code ] && [ -f build/backend/runtime-plan.json ] \
    && [ -f build/backend/requirements.txt ] && [ -f build/backend/requirements.lock ] || {
    echo "错误: 后端产物不完整（需 code/ + runtime-plan.json + requirements.txt + requirements.lock）"; exit 1
}

VERSION="$(cat VERSION 2>/dev/null || sed -n 's/^__version__ = "\(.*\)"/\1/p' backend-python/src/__init__.py)"
# 最终 .app 落到仓库上一级（X-iTrader/，与 X-iTrader-Server 等并列）便于分发；
# 拼装中间产物 build/backend 留在仓库内（已被 .gitignore 忽略）。
# 发布位置就是自动更新源：包先在隐藏的暂存目录里组装、签名、校验，通过后才移
# 过去。逐个签名要两分钟，这期间包有图标、能启动、版本号也是新的，只是封印
# 还没收尾——此时点更新就会把它装走，装好后签名校验不过（与服务端 build.sh
# 同一处理）
OUT_DIR="$(cd .. && pwd)"
FINAL_APP="$OUT_DIR/X-iTrader-Client.app"
STAGE_DIR="$OUT_DIR/.X-iTrader-Client.staging"
APP="$STAGE_DIR/X-iTrader-Client.app"
CONTENTS="$APP/Contents"
# 中途失败时不把半成品留在暂存目录里占空间
trap 'rm -rf "$STAGE_DIR"' EXIT

echo "==> 构建 Rust 壳并封装 Windows 全量包 ($VERSION)"
# Rust 壳（windows-rust/）是 Windows 分发物，和 .app 并列落到仓库上一级：
# 包名与 CI 产物一致（X-iTrader-Client-{version}-Windows.zip），本地更新源目录
# 就是安装包所在目录，Windows 侧检查更新时直接命中它（见 updater.py）。
RUST_TARGET="x86_64-pc-windows-msvc"
WIN_EXE="windows-rust/target/$RUST_TARGET/release/X-iTrader.exe"
if [ "$(uname -s)" = "Darwin" ]; then
    # macOS 交叉编译 Windows MSVC 需要 cargo-xwin：它下载 MSVC CRT/SDK 头文件与
    # 导入库，并调用 LLVM 的 clang-cl / lld-link / llvm-lib / llvm-rc 链接。
    # Homebrew 的 llvm 默认不在 PATH，这里补上（不存在则忽略）。
    for llvm_bin in /opt/homebrew/opt/llvm/bin /usr/local/opt/llvm/bin; do
        [ -d "$llvm_bin" ] && PATH="$llvm_bin:$PATH"
    done
    if ! cargo xwin --version >/dev/null 2>&1; then
        echo "错误: macOS 上交叉编译 Windows 壳需要 cargo-xwin" >&2
        echo "      安装: cargo install cargo-xwin（依赖 LLVM: brew install llvm）" >&2
        exit 1
    fi
    CARGO_WIN=(cargo xwin)
else
    CARGO_WIN=(cargo)
fi
# 与 CI 一致：crt-static 让 MSVC target 静态链接 CRT，单 exe 不依赖 VC++ 运行库。
# cargo-xwin 会在既有 RUSTFLAGS 上追加自己的链接参数，这里设置不会丢。
RUSTFLAGS="-C target-feature=+crt-static" "${CARGO_WIN[@]}" build \
    --manifest-path windows-rust/Cargo.toml --release --target "$RUST_TARGET"
[ -f "$WIN_EXE" ] || { echo "错误: 未找到 Rust 壳产物 $WIN_EXE"; exit 1; }

# 组装包目录：根级 X-iTrader.exe（壳）+ backend/（code/ 源码与清单）+ Assets/ +
# LICENSE.txt，与 CI 的 Assemble package 步骤保持同一布局。
WIN_STAGE="build/pkg"
rm -rf "$WIN_STAGE"
mkdir -p "$WIN_STAGE"
cp "$WIN_EXE" "$WIN_STAGE/X-iTrader.exe"
cp -R build/backend "$WIN_STAGE/backend"
cp -R shell-windows/Assets "$WIN_STAGE/Assets"
# AGPL-3.0 第 4 节：分发目标码时须附带许可证副本
cp LICENSE "$WIN_STAGE/LICENSE.txt"
for p in X-iTrader.exe backend/code/backend_entry.py backend/runtime-plan.json \
         backend/requirements.txt backend/requirements.lock; do
    [ -e "$WIN_STAGE/$p" ] || { echo "错误: Windows 包缺少 $p"; exit 1; }
done
WIN_ZIP_NAME="X-iTrader-Client-$VERSION-Windows.zip"
WIN_ZIP="$STAGE_DIR/$WIN_ZIP_NAME"
# 逐个列出顶层条目（不写 .）：zip 根下直接是程序目录内容，解压即安装根；
# 若带 ./ 前缀，updater 的 X-iTrader.exe 根级校验会认不出来。
(cd "$WIN_STAGE" && zip -rq "$WIN_ZIP" X-iTrader.exe backend Assets LICENSE.txt)

echo "==> 组装 $APP ($VERSION)"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR" "$CONTENTS/MacOS" "$CONTENTS/Resources"
cp "$BIN_PATH" "$CONTENTS/MacOS/X-iTrader-Client"
cp -R build/backend "$CONTENTS/Resources/backend"
# 应用图标候选（设置 → 应用图标页）：由 specs/generate_app_icons.py 生成，
# 运行时从 Bundle.main 的 AppIcons/ 子目录加载，用于 Dock 与菜单栏图标切换
cp -R mac-swift/Resources/AppIcons "$CONTENTS/Resources/AppIcons"
# 静态应用图标：Finder / 启动台里显示的固定图标。运行时改 Dock 图标只作用于
# 运行中的 Dock，不改磁盘上的 App 图标，缺这份 .icns 时 Finder 显示空白占位图。
cp mac-swift/Resources/AppIcon.icns "$CONTENTS/Resources/AppIcon.icns"
# AGPL-3.0 第 4 节：分发目标码时须附带许可证副本
cp LICENSE "$CONTENTS/Resources/LICENSE"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>X-iTrader-Client</string>
    <key>CFBundleDisplayName</key><string>X-iTrader-Client</string>
    <key>CFBundleIdentifier</key><string>com.itrader.shell</string>
    <!-- SwiftUI 默认菜单栏（文件/编辑/显示/窗口/帮助）由系统按本地化生成，
         声明开发区域为中文后即使系统首选语言是英文也显示中文 -->
    <key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
    <key>CFBundleExecutable</key><string>X-iTrader-Client</string>
    <!-- Finder / 启动台 / 右键「显示简介」里的固定图标（与 Contents/Resources/AppIcon.icns 对应） -->
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

echo "==> 签名"
# 优先用本机预置的个人证书：稳定 Identity 让 TCC（桌面文件夹访问等）授权不随
# 重打包漂移；本机没有该证书（如 CI）自动回退 ad-hoc。
# 注：keychain 里另有自建「X-代码签名」证书，缺代码签名扩展，codesign 直接报
# unknown exception，不能用，这里只认 Apple Development。
SIGN_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')
if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="-"
    echo "    未找到 Apple Development 证书，回退 ad-hoc"
else
    echo "    使用证书: $SIGN_IDENTITY"
fi
# 逐个签 Mach-O 后再签外层 bundle：backend onedir 依赖里混有 dist-info 等非代码
# 目录，--deep 会把它们当子 bundle 处理而报 "bundle format unrecognized"
find "$CONTENTS" -type f -print0 | while IFS= read -r -d '' f; do
    if file "$f" | grep -q "Mach-O"; then
        codesign --force --sign "$SIGN_IDENTITY" "$f" 2>/dev/null || true
    fi
done
codesign --force --sign "$SIGN_IDENTITY" "$APP"
# 逐文件签名用 `|| true`，签失败会静默漏过；整体复核一次，避免签坏的应用
# 拖到运行期才被 Gatekeeper 拦下（本地验证与 CI 发版走同一份脚本）
codesign --verify --strict "$APP"
echo "==> 签名校验通过"

echo "==> 发布到更新源"
# 旧包先挪进暂存目录（同卷改名，瞬间完成），新包再移入：两步之间发布位置
# 不存在，此刻的更新检查只会报找不到更新包，不会复制到残缺的包
if [ -e "$FINAL_APP" ]; then
    mv "$FINAL_APP" "$STAGE_DIR/old"
fi
if ! mv "$APP" "$FINAL_APP"; then
    # 挪不进去就把旧包放回去，发布位置不留空
    if [ -e "$STAGE_DIR/old" ]; then
        mv "$STAGE_DIR/old" "$FINAL_APP"
    fi
    echo "错误: 无法把新包移到 $FINAL_APP" >&2
    exit 1
fi
# Windows 全量包与 .app 并列发布；mv -f 同卷原子替换旧 zip，更新检查不会读到
# 写了一半的包
mv -f "$WIN_ZIP" "$OUT_DIR/$WIN_ZIP_NAME"
rm -rf "$STAGE_DIR"
APP="$FINAL_APP"

echo "完成: $APP"
echo "完成: $OUT_DIR/$WIN_ZIP_NAME"
