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
`/usr/local/bin/linpad-sillytavern`。脚本首次下载固定版本 SillyTavern，安装生产依赖，
然后启动 `127.0.0.1:8000`。网页服务就绪后，App 自动载入酒馆页面。

固定版本为 SillyTavern 1.19.1：
`82b64a45c34facbc98ff4b9f33c067d3ccab6a17`，要求 Node.js 20 或更新版本。
脚本沿用上游忽略 npm 安装脚本的策略，不自动更新酒馆或覆盖已有安装。
后续启动在依赖锁文件变化或依赖目录丢失时才重新安装 npm 包。

角色卡、聊天、配置和密钥保存在独立 App 的 Linux 文件系统内，默认安装目录为
`/root/SillyTavern`。运行时使用内置网页使 App 在使用期间保持前台；切去 Safari
或其他 App 后仍受 iPadOS 的后台暂停机制约束。

顶栏的 **Log** 查看启动输出，**Refresh** 重载页面或重试已退出的服务。
**JIT** 沿用系统的启用入口；启动时启用成功后再启动的 Linux 进程可使用 JIT。
模型调用通过酒馆连接配置的 API。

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
