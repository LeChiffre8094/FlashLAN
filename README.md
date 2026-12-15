# ⚡ 闪传 · FlashLAN (iOS)

> **极速 · 纯净 · 息屏挂机的 iOS 原生局域网无损文件传输工具**  
> 支持 **Wi-Fi 网页拖拽互传（免电脑端软件，Mac / Windows 通用）** 与 **远端锁屏拉取** 双模式，内置 OLED 纯黑防烧屏挂机模式与全格式浮窗播放器。

## ✨ 核心特性（v1.5.1 Build 9）

1. **🌐 Wi-Fi 网页极速互传（新增 · 免电脑端软件）**
   - **全平台零安装**：手机端一键开启原生 `Network.framework` HTTP 服务，在 Mac / Windows / iPad 浏览器打开显示的局域网地址或扫码即可使用。
   - **流式零内存直写**：原始二进制流 256 KB 分块直接落盘写入，10GB+ 超大视频全程内存占用极低，自动处理重名编号且不覆盖原文件。
   - **支持文件夹拖拽与双向互传**：网页端支持批量拖入文件或整个文件夹并自动逐个队列传输；同时支持在电脑浏览器直接下载手机本地文件（含断点续传 Range 支持）。

2. **🌙 OLED 防烧屏息屏挂机模式 (Zen Screen Mode)**
   - **全黑零功耗**：纯黑背景（`#000000`）、自动调低屏幕亮度至 0、隐藏顶部状态栏时间与电量，30 秒微距漂移防止 OLED 烧屏。
   - **双模式联动**：在 Wi-Fi 网页互传或远端拉取模式下均可一键开启，系统保持前台不断连、不休眠，实时显示传输速度、文件名与进度。

3. **📥 远端拉取与锁屏后台续传（保留）**
   - 保留完整的主机管理与远端目录浏览功能，可搭配电脑端共享工具（`LANTransferAssistant` / Caddy / NAS）实现锁屏界面后台自动顺序下载。

4. **🎬 全格式本地管理与浮窗预览**
   - 支持 MKV / MP4 / MOV / AVI / TS / FLAC 等常见格式，内置 FFmpeg 硬解优先浮窗播放器，并支持一键「在其他应用中打开（APlayer / Infuse 等）」、重命名、移动、复制与批量清理。

## 🛠️ 快速上手

### 方式一：Wi-Fi 网页互传（推荐，Mac / Windows 通用）
1. 确保 iPhone 与电脑连接同一 Wi-Fi。
2. 打开【闪传 LAN】，在底部【Wi-Fi 互传】页点击 **开启 Wi-Fi 互传**。
3. 在电脑浏览器输入手机显示的网址（如 `http://192.168.1.105:8088`），直接拖入文件或文件夹即可开始传输。
4. 传大批量文件时，点击手机右上角【息屏挂机】进入纯黑防烧屏模式，轻触屏幕任意处即可唤醒。

### 方式二：远端主机拉取（支持锁屏后台队列）
1. 在电脑端运行共享工具（如 `LANTransferAssistant` 或 `windows/Start-FlashLAN.bat`）。
2. 在 App 底部【主机】页添加电脑 IP 与端口，切换至【拉取】页勾选文件加入传输队列。

## 📦 项目构建 (GitHub Actions)

本项目配置了独立的 GitHub Actions 工作流（`.github/workflows/build.yml`）：
- **触发方式**：手动触发（`workflow_dispatch`）。
- **构建产物**：自动运行 32 项单元测试后，直接发布到仓库 **Releases** 页面（不生成占用额度的 Actions Artifact），附件为 `FlashLAN-v1.5.1-build9-unsigned.ipa`。
- **安装方式**：在仓库右侧 Releases 下载未签名 IPA，使用个人签名工具（TrollStore / AltStore / Sideloadly / 爱思助手等）安装。

## 📂 目录结构

```text
FlashLAN/
├── .github/workflows/build.yml     # GitHub Actions 自动化测试与 IPA 构建
├── project.yml                     # XcodeGen 工程规范（v1.5.1 Build 9）
├── FlashLAN.xcodeproj/             # Xcode 工程文件
├── windows/
│   └── Start-FlashLAN.bat          # Windows 可选直连共享脚本
├── iOS/FlashLAN/
│   ├── FlashLANApp.swift           # App 入口与后台会话桥接
│   ├── WiFiTransferServer.swift    # 原生 NWListener 流式 Wi-Fi 网页互传服务端与 Web UI
│   ├── ContentView.swift           # 双模式 UI：Wi-Fi 互传、传输、拉取、主机与息屏挂机
│   ├── DownloadEngine.swift        # 后台拉取引擎、本地文件操作与防休眠控制
│   ├── DirectoryBrowser.swift      # 远端目录 JSON / HTML 解析器
│   ├── FloatingVideoPlayer.swift   # App 内全格式视频浮窗播放器
│   ├── Models.swift                # 数据模型、分类图标与主机配置
│   ├── Info.plist                  # 权限声明与应用元数据
│   └── Assets.xcassets/            # App 图标集与主题色
├── Tests/
│   └── FlashLANTests.swift         # 单元测试套件（32 项）
└── README.md                       # 项目说明文档
```

## 📄 许可证
本项目基于 GPL-3.0 协议开源，第三方多媒体组件（KSPlayer、FFmpegKit、SwiftSoup）保留原许可协议。
