# 应用搭 · AppRadar

原生 macOS 菜单栏应用更新检查工具。扫描本机已安装的 App，经三路数据源比对最新版本，列出可更新项，并支持一键下载安装。

## 功能

- **三路更新源**
  - App Store：走 iTunes lookup 接口，检测到新版本后跳转 App Store 更新页（`mas upgrade` 在 macOS 27 上已失效，故不再尝试静默安装）
  - Homebrew Cask：走 Homebrew cask API 取版本与下载地址，自行下载 → 解包 → 校验 → 替换（不用 `brew install --cask --force`，因为只读挂载卷下 apply2files 会报 `Read-only file system`）
  - Sparkle appcast：解析 App 自带的 appcast XML，取版本、下载地址与 SHA256，下载后校验替换
- **一键更新**：单个更新或全部更新，自动处理 zip / dmg 包，替换前备份到临时目录
- **更新日志**：App Store 取 `releaseNotes`，Sparkle 取 appcast 的 `description`（HTML 会清理成纯文本），行内显示 3 行摘要，可展开全文
- **忽略规则**：可对单个 App 关闭检查，或整体关闭 App Store 渠道
- **菜单栏**：左键弹出面板；右键菜单首行直接显示当前版本（如「应用搭 1.8.3」），随后「检查应用搭更新」、「自动更新应用搭」勾选项（针对本应用自身，走 GitHub Releases）、「检查所有应用 / 更新所有应用」、打开主窗口、更新日志、退出
- **自更新**：从 GitHub Releases 取最新 tag 与 zip，下载 → 解包 → 校验 bundle id 与版本 → 生成替换脚本，等本进程退出后完成替换并重启
  - 手动：「检查应用搭更新」发现新版弹窗确认后安装
  - 自动：右键勾选「自动更新应用搭」后，每 6 小时静默检查一次（启动后 30 秒先跑一轮），发现带 zip 的新版直接替换重启；开关状态存在 UserDefaults，默认关闭
- **深浅色双外观图标**：`Resources/AppIcon.icon` 为 Icon Composer 分层格式，浅色层与深色层用 `hidden-specializations` 互斥显示，跟随系统外观自动切换

## 系统要求

macOS 14 或更高。

## 构建

```bash
./build.sh            # 编译 release 并打包为 应用搭.app
./build.sh debug      # 编译 debug
```

构建会做三件事：`swift build` 编译、组装 App 包、ad-hoc 签名。若本机装有 Xcode，`build.sh` 会调用 `actool` 把 `Resources/AppIcon.icon` 编译成 `Assets.car`（含浅色 / 深色两套 rendition）；没有 Xcode 时使用 `Resources/Assets.car` 中预生成的资源。

安装：

```bash
mv "/Applications/应用搭.app" /tmp/ 2>/dev/null
cp -R "应用搭.app" /Applications/
open "/Applications/应用搭.app"
```

## 命令行自检

```bash
"/Applications/应用搭.app/Contents/MacOS/UpdateRadar" --headless-check   # 打印检测结果表格
"/Applications/应用搭.app/Contents/MacOS/UpdateRadar" --self-check       # 只检查应用搭自身的最新 Release
"/Applications/应用搭.app/Contents/MacOS/UpdateRadar" --install "Kaset"   # 按名称片段安装
"/Applications/应用搭.app/Contents/MacOS/UpdateRadar" --show-window        # 启动并显示主窗口
```

## 目录结构

```
Sources/UpdateRadar/
  App.swift                 入口、菜单命令、通用视图组件
  StatusItemController.swift 自管 NSStatusItem：左键 popover / 右键 NSMenu
  SelfUpdate.swift          应用搭自身的更新检查与替换重启
  MenuBarPanel.swift        菜单栏面板
  MainWindow.swift          主窗口（侧边栏 + 列表 + 详情）
  MainWindowController.swift 窗口创建与激活
  Scanner.swift             扫描 /Applications 与常用目录中的 App
  Checkers.swift            App Store / Homebrew / Sparkle 三路检测器，appcast 解析
  Engine.swift              检测调度、忽略规则、状态汇总
  Installer.swift           下载、解包、校验、替换、备份
  Versioning.swift          版本号比较
  Models.swift              数据模型
  Headless.swift            命令行入口
Resources/
  Info.plist
  AppIcon.icon/             Icon Composer 图标工程（icon.json + Assets）
build.sh
```

## 图标素材

`Resources/AppIcon.icon/Assets/` 需要两张 1024×1024 PNG：`icon-light.png`（浅色外观，珊瑚红底 + 扁平夹子）与 `icon-dark.png`（深色外观，纯黑底 + 3D 深蓝夹子）。图标源图属私有素材，未纳入本仓库；自用构建时把两张图放回该目录即可，`icon.json` 已配置好图层与外观切换规则。

## 版本

当前 1.8.3（build 19）。
