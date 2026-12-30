<div align="center">

# G3800 Print Studio

**给 macOS 上的佳能 PIXMA G3800 / G3000 系列补上 Windows 驱动才有的功能**

手动双面打印 · 6 寸无边距照片 · A4 拼版 · 1:1 证件照 · 清洗与维护

[![macOS](https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](https://swift.org)
[![Universal](https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-Universal-blue)](#系统要求)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/youzi-39NO1/G3800-Print-Studio)](https://github.com/youzi-39NO1/G3800-Print-Studio/releases)

[下载](#安装) · [功能](#功能) · [使用说明](#使用说明) · [从源码构建](#从源码构建) · [常见问题](#常见问题)

</div>

---

## 为什么做这个

G3800 是一台不带自动双面的加墨式喷墨打印机。在 Windows 上，佳能驱动会一步步引导你手动翻纸，还附带 Easy-PhotoPrint 和一整套维护工具；在 macOS 上，这些全都没有：

- 系统打印对话框里没有「手动双面」选项，自己翻纸十有八九会印反或错页；
- 打印无边距照片要在一堆 PPD 选项里猜；
- 证件照经过无边距放大后尺寸不准；
- 喷头清洗、深度清洗、打印头对齐只能去翻一个很旧的实用工具。

G3800 Print Studio 是一个原生 SwiftUI 应用，直接调用你电脑上已经装好的佳能官方 CUPS 驱动，把这些功能补齐。

## 功能

### 手动双面打印
- 按 G3800 后部进纸托盘的实际走纸方向标定过：打完正面后**左右翻面、页面顶端朝上**放回去即可，长边、短边装订都是同一个手势
- 短边装订时背面自动旋转 180°
- 奇数页、多份打印时，单面末页会被集中放在最上面，提示你先取走，避免整叠错位
- 支持页码范围（`1-5, 8`，中文标点也可以）和带 `/Rotate` 的 PDF
- 一张 A4 纸的双面校准页，第一次使用时可以先确认方向

### 在任意应用里按 ⌘P 使用
- 一键安装一台本地虚拟打印机「**G3800 双面打印**」（无需管理员密码）
- 在 Word、WPS、Safari、预览等任意应用里按 ⌘P 选它打印，文档会以矢量 PDF 送到本应用，进入双面流程
- 虚拟打印机只监听 `127.0.0.1`，文档不会离开你的电脑
- 关闭主窗口后应用留在菜单栏继续接收任务

### 照片
- **6 寸无边距**：使用佳能 PPD 的 `4x6.FullBleed`、无边距溢出量和相纸类型参数
- **A4 拼版**：2 / 4 / 6 / 9 / 12 宫格或自定义行列，页边距、间距、裁切线，自动分页
- **证件照**：一寸、二寸、签证等预设与自定义毫米尺寸，按实际尺寸 1:1 输出（刻意避开无边距模式约 3.5% 的放大），6 寸相纸可排 10 张一寸

### 维护
在应用里直接执行，不必打开佳能实用工具：

| 清洁 | 检测 | 设置 | 系统 |
| --- | --- | --- | --- |
| 清洗（全部 / 黑色 / 彩色）<br>深度清洗<br>系统清洗<br>底板清洁<br>滚轴清洁 | 喷嘴检查<br>打印头对齐<br>打印对齐值<br>连接检测 | 静音模式（含定时）<br>关闭打印机 | 恢复暂停的队列<br>清空卡住的任务<br>虚拟打印机管理 |

维护指令通过佳能驱动自带的 `Command2CanonIJ` 过滤器以标准 CUPS 命令发送，与官方实用工具使用的是同一条通道。图标在运行时从本机已安装的佳能驱动中读取，本项目不包含任何佳能的资源文件。

## 系统要求

- macOS 13 Ventura 或更新版本，Apple Silicon 与 Intel 均原生支持
- 已安装 [佳能官方 G3000 series CUPS 驱动](https://ij.start.canon/)，并在「系统设置 → 打印机与扫描仪」中添加了打印机（推荐 USB 连接）
- 已在 PIXMA G3800（G3000 series 驱动）上实机测试；同驱动的 G3000 / G3010 / G3100 系列理论上可用，欢迎反馈

## 安装

1. 在 [Releases](https://github.com/youzi-39NO1/G3800-Print-Studio/releases) 下载最新的 `G3800-Print-Studio-*-Universal.dmg`
2. 打开 DMG，把 **G3800 Print Studio** 拖进「应用程序」
3. 本应用没有使用 Apple 付费开发者证书公证，首次打开如提示「已损坏」或「无法验证开发者」，任选其一：
   - 运行 DMG 里附带的 `首次打开解除隔离.command`
   - 或在终端执行：
     ```bash
     xattr -cr "/Applications/G3800 Print Studio.app"
     ```
   - 或在「系统设置 → 隐私与安全性」底部点「仍要打开」

## 使用说明

**第一次打开**：菜单栏「打印机 → 检查打印环境…」会检查驱动、打印机队列和系统打印入口是否就绪。

**双面打印一份 PDF**
1. 把 PDF 拖进「双面打印」页面（或通过 ⌘P 送进来）
2. 选择装订方式、页码和份数，点「打印正面」
3. 正面打完后会弹出提示：如有单面末页先取走，然后把整叠纸**左右翻面、顶端朝上**放回后部托盘
4. 点「打印背面」

> 第一次用建议先点「双面校准…」，用一张纸确认方向。如果背面页序反了，可以在「高级」里打开「背面倒序」。

**在其他应用里直接用**：在「维护 → 系统」或双面打印页右侧启用「系统打印接管」，之后在任何应用按 ⌘P，选择「G3800 双面打印」即可。

## 从源码构建

只需要 Xcode Command Line Tools，不需要完整的 Xcode。

```bash
git clone https://github.com/youzi-39NO1/G3800-Print-Studio.git
cd G3800-Print-Studio

swift run G3800SelfTest    # 自检：排版、渲染、CUPS 解析、本地 IPP 服务
./build_app.sh             # 构建 arm64 + x86_64 通用版 .app
./package_dmg.sh           # 打包并校验 dist/*.dmg
```

开发时也可以直接运行：

```bash
swift run G3800PrintStudio
```

> `G3800SelfTest` 中的部分用例会读取本机 CUPS 状态，并临时注册一个本地测试队列（结束后自动删除）。它不会向真实打印机发送任何打印或维护任务。

## 项目结构

```
Sources/
├── G3800Core/                  # 与界面无关的核心逻辑
│   ├── CUPSService.swift       # lp / lpstat / lpoptions / lpadmin 封装，与系统语言无关的解析
│   ├── PDFRenderEngine.swift   # 双面分面、照片、拼版、证件照的 PDF 渲染
│   ├── LocalIPPServer.swift    # 纯 Swift 实现的本地 IPP/2.0 服务（虚拟打印机）
│   └── Models.swift
├── G3800PrintStudio/           # SwiftUI 应用
│   ├── DuplexView.swift
│   ├── Photo4x6View.swift
│   ├── CollageA4View.swift
│   ├── IDPhotoView.swift
│   ├── MaintenanceView.swift
│   └── ...
└── G3800SelfTest/              # 无需 XCTest 的自检程序
```

### 实现要点

- 佳能 PPD 默认 `OutputOrder=Reverse`，所有任务都显式指定 `OutputOrder=Normal`，否则双面页序会乱
- 新版 macOS 下 `lpstat` 会输出中文且忽略 `LC_ALL=C`，因此队列与状态改用 `lpstat -e` 和 `lpoptions -p` 解析
- 证件照使用非无边距页面尺寸，栅格化时 `preTransformP=0x0`，保证物理尺寸准确
- 虚拟打印机通过 `lpadmin -m everywhere` 注册，CUPS 会自动生成带长边 / 短边双面选项的 PPD，整个过程不需要 sudo

## 常见问题

<details>
<summary><b>这是一个真正的打印机驱动吗？</b></summary>

不是。它不替换佳能驱动，而是在其之上工作：负责排版、分面、引导翻纸和发送维护指令，最终的栅格化和与打印机的通信仍由佳能官方驱动完成。所以必须先装好官方驱动。
</details>

<details>
<summary><b>正面打完后背面印反了 / 页序不对</b></summary>

先用「双面校准…」打一张测试页确认翻纸方式。翻纸时保持页面顶端朝上，像翻书一样左右翻，空白面朝向自己放回后部托盘。如果方向正确但页序相反，打开「高级 → 背面倒序」。
</details>

<details>
<summary><b>Wi-Fi 连接的打印机暂停或无法连接</b></summary>

开启了 VPN（尤其是 TUN 模式）时，局域网打印机可能无法访问，队列会被自动暂停。可以关闭 VPN 或改用 USB 连接，然后在工具栏或「维护 → 系统」里点「恢复」。
</details>

<details>
<summary><b>维护按钮是灰色的</b></summary>

当前选中的不是佳能队列，或者本机没有安装佳能驱动的维护组件（`Command2CanonIJ`）。请在工具栏切换到 Canon G3000 series 队列。
</details>

<details>
<summary><b>如何卸载虚拟打印机？</b></summary>

在「维护 → 系统」里点「移除」，或在终端执行 `lpadmin -x G3800_Duplex_Virtual`。
</details>

## 参与贡献

欢迎提交 Issue 和 Pull Request，尤其是：

- 其他 G 系列或 PIXMA 型号的测试反馈（请附上 `lpoptions -p <队列名> -l` 的输出）
- 不同进纸方式下的双面方向反馈

提交代码前请先确保 `swift run G3800SelfTest` 全部通过。

## 免责声明

本项目为个人开源项目，与佳能（Canon Inc.）无任何关联，也未获其认可。Canon、PIXMA 是 Canon Inc. 的注册商标。清洗类维护操作会消耗墨水，请按需使用。

## 许可证

本项目以 [GNU General Public License v3.0](LICENSE) 授权。你可以自由使用、修改和再分发，但基于本项目修改后发布的版本也必须以 GPLv3 开源并保留原作者署名。
