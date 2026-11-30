# SillyTavern Runtime for iPad

这个分支把 LinPad 作为 ARM64 Linux 执行环境使用，App 启动后直接进入本机酒馆。

保留：Linux 系统调用兼容层、ARM64 解释器与 JIT、fakefs 文件系统、网络、进程执行、
最小 Alpine、Node.js/npm/git，以及显示酒馆网页的原生 WKWebView。

专用构建移除了 DesktopKit 的编译与链接依赖，关闭 virtio-gpu/MoltenVK，
不启动 Wayland、Linux Firefox、桌面、主题、商店及 Linux 音视频桥接。
酒馆前端的页面、触摸和渲染由 iPadOS 的 WebKit 处理。

源码基于上游 main 的 `dcde856f9b40bed0b103ed64dd335d7db6879971`，
保留该版本执行层的修复；分支为 `feature/sillytavern-runtime`。
原版 LinPad 的工程仍然保留，专用工程由下面的脚本另外生成。

## 现在就能尝试的原版终端入口

在 iPad 的系统设置中打开 LinPad（或 Linux for iPad）的设置页，关闭 **Desktop**，
然后彻底关闭并重新打开 App，可进入原项目已有的全屏终端。
这是现有 App 的功能，不需要安装本分支。专用版会进一步替换这个入口，直接显示酒馆。

## 构建专用 App

需要 Apple Silicon Mac、Xcode，以及：

```sh
brew install llvm lld meson ninja libarchive pkg-config
export PATH="/opt/homebrew/opt/lld/bin:/opt/homebrew/opt/llvm/bin:$PATH"
```

如果通过 Git 获取源码，先获取构建依赖：

```sh
git submodule update --init --depth 1 -- deps/libapps deps/libarchive
```

下载包已附带这两个子模块的源码，使用下载包时跳过这一步。

从仓库根目录构建 ARM64 命令行执行器，供镜像制作使用：

```sh
meson setup build-runtime -Dguest_arch=arm64 -Djit=enabled -Dvirtgpu=disabled --buildtype=release
ninja -C build-runtime ish tools/fakefsify
bash runtime/sillytavern/build-rootfs.sh
python3 runtime/sillytavern/make-project.py
```

镜像脚本校验 Alpine 3.21.0 基础包的 SHA-256，只安装 Node.js、npm、git、curl、
CA 证书及 bash，输出 `runtime/sillytavern/out/root.tar.gz`。
生成器输出 `SillyTavernRuntime.xcodeproj` 与单窗口 Info.plist。

编译设备版本；开发者账号与应用标识由你填写：

```sh
xcodebuild -project SillyTavernRuntime.xcodeproj -scheme SillyTavernRuntime \
  -configuration Release -destination generic/platform=iOS \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM='<your team>' ROOT_BUNDLE_IDENTIFIER='com.example.linpad' \
  SYMROOT="$PWD/build-runtime-ios" build
```

输出为 `build-runtime-ios/Release-iphoneos/LinPad Runtime.app`，可用现有侧载工具打包安装。
专用版使用 `.sillytavern` 的独立 bundle id 和 App Group，数据与原版桌面 App 分开。
最低版本为 iPadOS 17.0。

## 首次启动

App 沿用 LinPad 的 JIT 启用流程，Linux 内核就绪后自动执行
`/usr/local/bin/linpad-sillytavern`，启动 `127.0.0.1:8000`，网页服务就绪后自动载入酒馆页面。

固定版本为 SillyTavern 1.19.1：
`82b64a45c34facbc98ff4b9f33c067d3ccab6a17`，要求 Node.js 20 或更新版本。
CI 构建的镜像已预装这个版本、生产依赖（`npm ci --omit=dev --ignore-scripts`）和预编译的
前端库（`data/_webpack`），首次启动不需要联网下载。用 `LINPAD_ST_PREINSTALL=0` 构建的
镜像则在首次启动时下载安装。脚本不自动更新酒馆，也不覆盖已有安装。

### 预装扩展

`extensions.txt` 列出随镜像安装的第三方扩展（全局安装到
`public/scripts/extensions/third-party/`，固定提交，保留 git 仓库以便在扩展管理里更新）：

| 目录 | 扩展 |
|---|---|
| `JS-Slash-Runner` | 酒馆助手 |
| `ST-Prompt-Template` | 提示词模板 |
| `st-memory-enhancement` | 记忆增强表格 |
| `LittleWhiteBox` | 小白X |

每个扩展只自动安装一次：用户删掉的不会再装回来；下载失败的会在下次启动时重试。
记录在 `/root/.local/share/linpad-sillytavern/extensions.seeded`。

镜像构建会在模拟器里真正启动一次酒馆，检查首页、`lib.js` 和每个扩展的 `manifest.json`
都能访问，失败则构建失败。

### 界面

顶栏分三页：

- **酒馆**：酒馆网页（WKWebView，支持 Mac 上 Safari 的网页检查器调试）。
- **日志**：服务端输出（酒馆默认 DEBUG 级别，每次发给模型 API 的请求体都会打印）和网页控制台
  （包括酒馆助手脚本所在的 iframe）。可按 全部 / 服务端 / 网页 / 错误 过滤，支持搜索、拷贝、
  分享和清空；「记录网页控制台」可关闭。
- **终端**：同一个 Linux 系统里的交互式 shell（LinPad 的终端），可直接用 git、npm、node。

右上角菜单里的「重启酒馆服务」会停止并重新启动 Node 进程。**JIT** 沿用系统的启用入口。
模型调用通过酒馆连接配置的 API。

## 安装与 SideStore

CI 每次构建都会发布一个 GitHub Release（`st-runtime-v<版本>-b<构建号>`），并更新
`sidestore-source` 分支上的 SideStore 源：

```
https://raw.githubusercontent.com/<owner>/<repo>/sidestore-source/apps.json
```

在 iPad 的 SideStore 里添加这个源，就能直接安装、更新，并由 SideStore 在设备上续签，
不需要电脑（SideStore 本身首次安装和配对仍需一次电脑或 iloader）。

## 已完成的验证

Linux 环境已验证工程转换的结构与序列化、首次安装固定版本、依赖安装失败处理、
重复启动和用户数据保留，共 7 项自动测试。工程可在 Linux 上用测试解析器生成并检查；
构建 Mac 使用自带的 plutil，无需安装该 Python 包。

```sh
python3 -m pip install openstep-parser
python3 -m unittest discover -s runtime/sillytavern -p 'test_*.py' -v
```

当前工作环境没有 Apple SDK，设备 App、最小 ARM64 镜像及 iPadOS 17.6.1 上的端到端运行
仍待 Mac/Xcode 与真机验证。这是可供编译验证的第一版源码。

实际 SillyTavern 1.19.1 已在宿主 Linux x86_64 / Node.js 24.22.3 上通过本启动脚本运行，
访问 `127.0.0.1:8000` 返回 HTTP 200 的酒馆页面。该验证覆盖真实服务和启动参数，
ARM64 兼容层、JIT 与 WKWebView 的组合仍需上述设备验证。
