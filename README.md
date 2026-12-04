# 摸鱼阅读 MoyuReader

一个 macOS 上的「摸鱼」EPUB 阅读器。单文件 Objective-C + AppKit / WebKit 实现，**零第三方依赖**，窗口可伪装、可一键隐藏，适合在办公场景下低调阅读。

![icon](docs/icon.png)

## 特性

- **EPUB 阅读**：解析 EPUB 容器，按章节渲染，支持目录跳转与阅读进度记忆。
- **摸鱼伪装**：窗口半透明 / 低调形态，鼠标移开自动收敛，老板键一键隐藏。
- **全局热键**：`⌃⌥R` 唤出 / 隐藏阅读窗口。
- **书库管理**：导入过的书记录在本地，快速续读。
- **全文搜索**：在当前书内检索关键词并定位章节。
- **原生轻量**：不依赖 Electron / Qt，启动快、占用低；支持 Intel 与 Apple Silicon。

## 环境要求

- macOS 13.0+
- Xcode Command Line Tools（`xcrun clang`）

## 构建

本机架构：

```bash
./build.sh
```

通用二进制（arm64 + x86_64，用于分发）：

```bash
./scripts/build-universal.sh
```

产物为当前目录下的 `摸鱼阅读.app`，已 ad-hoc 签名。

## 安装 / 运行

把 `摸鱼阅读.app` 拖入 `/Applications` 或 `~/Applications`。首次打开若被 Gatekeeper 拦截：

```bash
xattr -dr com.apple.quarantine /path/to/摸鱼阅读.app
```

或右键 → 打开。

## 已知限制

- 书库上限 30 本（NSUserDefaults 存储）。
- 搜索每章仅取首个命中、结果上限 400 条；TXT 编码按 UTF-8 处理。
- 屏幕共享 / 录屏时窗口仍可见（未做 `NSWindowSharingNone`）。
- `⌘Tab` 切走时窗口不会自动隐藏（仅鼠标移开触发收敛）。

## 目录结构

```
Sources/MoyuReader.m   全部实现（单文件）
build.sh               本机构建
scripts/build-universal.sh  通用二进制构建
Info.plist             Bundle 元信息
AppIcon.icns           应用图标
docs/icon.png          图标源图
```

## License

MIT