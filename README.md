# AirNotch

专为 Apple Silicon MacBook 刘海屏打造的**零轮询、待机与播放态 `0.0%` CPU、绝不遮挡浏览器鼠标悬停**的原生轻量灵动岛工具。

无需安装几十 GB 的完整 `Xcode.app`，仅凭 macOS CommandLineTools（Swift + Clang）即可在 6 秒内完成原生 `arm64` Release 编译与打包。

---

## 为什么做 AirNotch？

市面上部分刘海屏增强工具为了省事，在屏幕顶部常驻铺设一块 `1470 × 250` 级别的高层级（`CGWindowLevel = 25+`）透明窗口并配合高频后台轮询 / SwiftUI 蒙版重绘，会导致两个严重副作用：
1. **网页鼠标悬停失灵**：最大化浏览器的标签栏与页面顶部区域被透明窗口吞掉 `mouseMoved` 事件，导致网页链接不变手型、悬停浮层无法展开；
2. **后台空转高 CPU 占用**：即使不碰刘海，音乐频谱或轮询定时器也会持续吃掉 `5% ~ 12%` CPU。

**AirNotch 的工程约束：**
- **物理死区严格锁死**：收起状态下，窗口下边界严格控制在物理摄像头刘海高度（默认自动探测如 `32 pt`）以内，下方浏览器与桌面区域 **0 像素覆盖**；
- **全链路事件驱动 + GPU 合成动画**：全局媒体状态、音频声道切换、下载目录监听、电源状态全部基于系统回调/内核事件（`0` 个后台轮询定时器、`0` 个全局 `CGEventTap`）；音频跳动波纹由 `WindowServer` 直接在 GPU 合成 `CAShapeLayer`，实测持续放歌状态下主进程与桥接进程均为 **`0.0%` CPU**。

---

## 功能特性

### 1. 常驻音乐小岛与三段式卡片滑动切歌
- **全局音视频接管**：内置事件驱动 `MediaBridge.dylib`，同时支持 **Spotify / Apple Music / 网易云 / QQ 音乐** 及 **Chrome / Safari / Edge 网页音视频（Bilibili、YouTube 等）**；
- **12 色相桶主题色自适应**：切歌时提取专辑封面高饱和主色，自动渲染右侧 4 柱 GPU 音频波纹、播放进度条以及展开面板的径向暗色氛围柔光与描边；
- **触控板双指手势（零全局钩子）**：
  - 光标位于面板上时**双指左右搓动**触发**跟手实体卡片槽滑动**（未达阈值松手自动弹性回弹防误触；越过阈值后旧卡滑出离场 → 下发切歌指令 → 待播放器回传新歌元数据后携带新封面从对侧丝滑弹入，彻底消除旧歌名闪烁）；
  - **双指上推**一键收起展开面板或通知卡片；**收起态右键点击主刘海**可在不展开大面板的情况下直接盲操播放/暂停。

### 2. 水滴分体倒计时 + 交互式到点闹钟卡片
- **单活动态**：仅开启倒计时时，主岛左右对称显示 `[橙色环形进度条 ○ | 摄像头 | mm:ss]`；
- **并发水滴分体小岛**：当**放歌与倒计时同时进行**时，主岛保持居中不偏移，侧边自动分裂出原生灵动岛同款独立水滴胶囊 `(○ 14:52)`：
  - 支持在偏好设置中自由选择分体胶囊位于**主岛左侧 / 主岛右侧**，以及**主岛左右翼（封面/波纹）互换**；
  - 在水滴胶囊上**左键点击直接暂停/继续**，**右键点击直接取消**；
- **到点交互闹钟卡片**：归零瞬间自动下拉展开琥珀色提醒卡片，显示**超时正计时 `+00:xx`**、**`[↻ 再来一轮]`** 与 **`[✕ 关闭]`** 按钮，配合多轮防漏提示音（14 秒无人操作自动静音）与系统通知中心横幅兜底。

### 3. 音频输出波纹位翻转圆环 + 面板内一键切声道
- **零蓝牙 TCC 弹窗监听**：基于 `CoreAudio` + `AudioToolbox` + `IOKit` 监听默认输出设备变化；
- **波纹原位双面硬币翻转**：
  - **第一面（电量比例）**：直接在音频波纹槽位显示**红（`≤15%`）/ 黄（`16%~30%`）/ 绿（`>30%`）三档电量比例圆环 + 纯白设备轮廓**（MacBook / AirPods Pro / AirPods Max / 头戴耳机 / 外接显示器等）；
  - **第二面（实时音量比例）**：`1.25 s` 后二次重采样蓝牙恢复音量并原地翻转为**当前音量比例绿环 + `✓`**；若当前处于 **`0` 音量或系统静音**，自动切换为**琥珀橙零点刻度 + `🔇` 静音斜杠喇叭**，避免无声误判；
- **常驻音量状态与防误触展开式音量条 + 声道一键切换**：媒体卡右上角常驻显示当前音量/静音胶囊（默认锁定滚轮，杜绝滑动切歌时误触爆音），**点击后在卡内展开音量滑条**——展开态下支持**一键静音/记忆恢复、拖拽滑杆以及双指滚轮微调音量**（面板收起后自动重新上锁）；旁侧提供设备切换按钮一键切换扬声器 / 耳机 / 外接显示器声道。

### 4. `~/Downloads` 零轮询下载直拖卡片 + 文件暂存架 / AirDrop
- **下载完成直拖卡片**：基于内核 `kqueue`（`DispatchSource.makeFileSystemObjectSource`）监听 `~/Downloads`，自动过滤 `.crdownload` / `.download` / `.part` 等未完成临时文件；文件落盘即探出青色卡片，**按住文件胶囊可直接从刘海拖入聊天窗口或网页上传框**，也支持一键 `[+ 暂存]` 或 `[访达]` 定位；
- **文件拖拽暂存架 + AirDrop 直投槽**：仅在按住左键拖拽文件/图片靠近刘海时自动展开接住，支持多文件暂存、单个拖出、**按住一键全部合并拖出**以及右侧 **AirDrop 隔空投送直投区**。

### 5. 双模一键熄屏（不休眠不断网）+ 防休眠（咖啡因）
- **一键熄屏**（面板按钮支持**左键触发默认模式、右键直接触发另一种模式**）：
  - **模式 A（关背光免密秒亮，默认左键）**：将显示器硬件背光降至 `0.0` 关闭 LED 背光并持有防系统休眠锁，不触发 macOS“显示器关闭立即要求输入密码”；内置**鼠标静止稳态上锁（Quiescence Arming）机制**——自动吸收点完按钮松手离开鼠标时的手部余动，待鼠标彻底静止稳定后才进入位移唤醒待命（`≥ 38 pt` 意图移动或任意按键/点击 `0.05 s` 秒回桌面，高灵敏度鼠标不误亮）；
  - **模式 B（系统级显示器硬件下电，默认右键）**：等待手部松开鼠标静止稳定后调用 `/usr/bin/pmset displaysleepnow` 执行硬件级显示器休眠（外接屏同黑；若同时开着防休眠会自动临时挂起屏幕锁并在点亮后恢复，保留后台任务不断网）；
- **防休眠（咖啡因）**：基于 `IOPMAssertion` 一键保持常亮与后台不休眠；开启期间菜单栏图标自动切换为**实心咖啡杯**并带 `✓` 勾选提示，不点开菜单也能一眼确认状态；
- **全屏应用 / 视频免打扰**：可选在全屏空间或全屏观影时自动静默弹窗卡片并暂停顶边误触展开；
- **电源 / 低电量灵动胶囊**：基于 `IOPSNotificationCreateRunLoopSource` 事件回调提示电源接通与低电量告警。

### 6. 像素级黑框校准与防手滑边界控制
- **黑框宽 / 高像素级微调**：支持滑块与 `±1 pt` 步进微调，调节时刘海边缘实时亮起青色校准轮廓线；
- **两段式悬停与移出防抖**：移入 `0 ms` 即时对称微弹 + 触控板震动反馈，停满**移入展开时间**（`50 ~ 1000 ms` 可调）后黑框先包裹展开再浮现内部控件；展开态自带 `+18 pt` 边缘缓冲圈与可调**移出延迟收起时间**（`100 ~ 1500 ms`，默认 `400 ms`），点击底部边缘按钮手滑越界不误收起。

---

## 安装与使用

### 方式一：直接下载预编译安装包（GitHub Releases）
1. 前往本仓库 **Releases** 页面下载最新 `AirNotch-v*-macOS-arm64.dmg`（或 `.zip`）；
2. 将 `AirNotch.app` 拖入 `/Applications`（应用程序）文件夹；
3. 由于开源构建采用 Ad-hoc 签名（未绑定付费 Apple Developer ID 公证），首次从浏览器下载打开前请在终端执行一次以下命令清除下载隔离属性：
   ```zsh
   xattr -cr /Applications/AirNotch.app
   open /Applications/AirNotch.app
   ```
4. 再次双击 `/Applications/AirNotch.app`（或点击展开刘海右上角「设置」/ 菜单栏图标）即可打开**偏好设置**。

### 方式二：从源码本地一键编译安装（仅需 CommandLineTools）
环境要求：**Apple Silicon Mac（M1 / M2 / M3 / M4）**，**macOS 14.0+**，已安装命令行开发工具（`xcode-select --install`）。

```zsh
git clone https://github.com/dianzhh/AirNotch.git
cd AirNotch
zsh Scripts/build_and_install.sh
open /Applications/AirNotch.app
```

---

## 目录结构

```text
AirNotch/
├── Package.swift                       # SwiftPM 工程定义（macOS 14+ 原生框架链接）
├── MediaBridge/
│   ├── MediaBridge.m                   # MediaRemote 事件订阅与控制动态库（零轮询推送）
│   └── mediabridge.pl                  # 轻量宿主桥接脚本（随主进程 stdin EOF 自动退出）
├── Sources/AirNotch/
│   ├── AirNotchApp.swift               # 应用入口、单实例保护、菜单栏与信号安全恢复
│   ├── AppSettings.swift               # UserDefaults 持久化配置与开机自启（SMAppService）
│   ├── NotchGeometry.swift             # 刘海物理安全区探测与顶边越界包络几何计算
│   ├── NotchPanelController.swift      # 无焦点 NSPanel 状态机、手势物理模型与防抖控制
│   ├── MediaManager.swift              # 全局音视频状态同步与按需进度更新
│   ├── AudioDeviceManager.swift        # CoreAudio 默认输出监听、设备切换与实时音量采样
│   ├── DownloadsMonitor.swift          # ~/Downloads 内核 kqueue 新文件落盘检测
│   ├── ShelfManager.swift              # 多文件/图片暂存架管理
│   ├── SystemUtilities.swift           # 防休眠、双模一键熄屏、电源监听与交互式倒计时
│   └── Views/
│       ├── NotchRootView.swift         # 主岛、分体水滴胶囊、波纹位翻转圆环与通知卡片视图
│       ├── NotchShape.swift            # 顶部凹耳平滑贝塞尔曲线刘海路径与左右键分发器
│       ├── AudioWaveView.swift         # WindowServer GPU CAShapeLayer 波纹与 12 色相桶取色
│       ├── MediaControlView.swift      # 三段式滑动媒体卡、声道菜单与底部快捷工具栏
│       ├── FileShelfView.swift         # 多文件原生拖拽源（NSDraggingSource）与 AirDrop 槽
│       └── SettingsWindowController.swift # 偏好设置面板
├── Scripts/
│   ├── build_and_install.sh            # 一键编译 MediaBridge + Swift Release + 图标打包签名
│   └── generate_icon.swift             # 矢量生成全尺寸 Retina AppIcon.icns
└── .github/workflows/
    └── release.yml                     # GitHub Actions 自动构建与 Tag 发版工作流
```

---

## 自动发版流程（GitHub Actions）

仓库已内置 [`.github/workflows/release.yml`](.github/workflows/release.yml)：
- **日常推送 `main` 分支**：自动在 `macos-15`（Apple Silicon `arm64`）环境验证 Release 编译与签名完整性并产出构建产物；
- **打标签自动发布 Release**：只需在本地推送 `v*` 版本标签，GitHub Actions 会自动编译并将版本号写入 `Info.plist`，打包生成 `.dmg`、`.zip` 与 `SHA256SUMS.txt`，自动创建带有安装说明与变更日志的 GitHub Release：
  ```zsh
  git tag v1.0.0
  git push origin main --tags
  ```
- 也支持在仓库 **Actions → Build & Release AirNotch → Run workflow** 页面手动填写版本号一键触发发版。
