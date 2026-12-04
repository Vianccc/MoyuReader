# MoyuReader · 摸鱼阅读

**A discreet EPUB reader for macOS.** A single-file Objective-C + AppKit / WebKit implementation with **zero third-party dependencies** — the window can blend into your desktop and hide with one hotkey, made for quiet reading at work.

> **Format support: EPUB only.** TXT, PDF, MOBI and other formats are not supported.

![icon](docs/icon.png)

## Features

- **EPUB reading** — parses the EPUB container, renders chapter by chapter, with table-of-contents navigation and remembered reading progress
- **Stealth mode** — translucent / low-profile window, auto-dim when the mouse leaves, a boss key to hide it instantly
- **Global hotkey** — `⌃⌥R` shows / hides the reader window
- **Library** — imported books are kept locally for quick resume
- **Full-text search** — search keywords within the current book and jump to the chapter
- **Native & lightweight** — no Electron / Qt, fast startup and low footprint; runs on Intel and Apple Silicon

## Requirements

- macOS 13.0+
- Xcode Command Line Tools (`xcrun clang`)

## Build

Local architecture:

```bash
./build.sh
```

Universal binary (arm64 + x86_64, for distribution):

```bash
./scripts/build-universal.sh
```

The build produces `摸鱼阅读.app` in the current directory, ad-hoc signed.

## Install / Run

Drag `摸鱼阅读.app` into `/Applications` or `~/Applications` — or download the ready-made app from the [v1.2.1 Release](https://github.com/Vianccc/MoyuReader/releases/tag/v1.2.1). If Gatekeeper blocks the first launch:

```bash
xattr -dr com.apple.quarantine /path/to/摸鱼阅读.app
```

or right-click → Open.

## Known limitations

- Library is capped at 30 books (stored in NSUserDefaults)
- Search returns the first hit per chapter only, capped at 400 results; TXT encoding is handled as UTF-8
- The window stays visible during screen sharing / recording (no `NSWindowSharingNone`)
- Switching away with `⌘Tab` does not auto-hide the window (only mouse-leave triggers the fade)

## Project layout

```
Sources/MoyuReader.m        the whole implementation (single file)
build.sh                    local build
scripts/build-universal.sh  universal binary build
Info.plist                  bundle metadata
AppIcon.icns                app icon
docs/icon.png               icon source image
```

## License

MIT — see [LICENSE](LICENSE).

---

## 中文介绍

一个 macOS 上的「摸鱼」EPUB 阅读器。单文件 Objective-C + AppKit / WebKit 实现，**零第三方依赖**，窗口可伪装、可一键隐藏，适合在办公场景下低调阅读。

> **格式支持：仅支持 EPUB 电子书。** TXT、PDF、MOBI 等其他格式均不支持。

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

产物为当前目录下的 `摸鱼阅读.app`，已 ad-hoc 签名。也可直接到 [v1.2.1 Release](https://github.com/Vianccc/MoyuReader/releases/tag/v1.2.1) 下载打包好的应用。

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

MIT，见 [LICENSE](LICENSE)。
