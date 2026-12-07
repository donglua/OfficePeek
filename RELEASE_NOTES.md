# OfficePeek v0.9.0 发版说明 (Release Notes)

🎉 **OfficePeek v0.9.0 正式发布！**

OfficePeek 是一款专为 macOS 打造的**轻量、极速、离线**的原生 Office 文档查看器，支持 Word (`.docx`)、PowerPoint (`.pptx`)、Excel (`.xlsx`) 以及纯文本表格 (`.csv`、`.tsv`)。底层基于 **JZOfficeKit**（Rust 高性能解析核心 `jz-office-core` 与 Apple `CoreGraphics` / `CoreText` 矢量渲染引擎）构建，无 Electron、无 WebView、零多余后台依赖。

在 **v0.9.0** 版本中，OfficePeek 全面对齐 **JZOfficeKit v0.20.0** 最新核心引擎，新增 **DOCX 分页排版与多页矢量 PDF / 按页高清 PNG 导出**、**DOCX 可点击大纲目录侧边栏**、**跨格式超链接识别与悬浮目标胶囊预览（含文档内跳转）**、**PPTX 表格样式级联（`tableStyles.xml`）/ 行高内边距 / 边框** 以及 **PPTX / XLSX 非矩形图片遮罩裁剪与描边**，同时进一步精简核心依赖体积。

---

## 🚀 v0.9.0 核心更新亮点

### 1. DOCX 分页排版、大纲目录与多页导出
- **按页切分预览与分页统计**：
  - 接入 `pageHeight` 与段前分页符（`<w:pageBreakBefore/>` / `<w:br w:type="page"/>`），支持 DOCX 按页排版预览、工具栏上下翻页（`⌘ + ←` / `⌘ + →`）以及侧边栏文档信息分页总数显示；
  - `OfficeExporter` 与 `OfficePageRenderer` 同步支持 DOCX 多页矢量 PDF 导出与按指定页码导出高清 PNG（含页眉页脚与准确分页裁切）。
- **可点击 DOCX 大纲目录**：
  - 自动提取 DOCX 标题样式（`Heading 1~6` / 中文标题样式）与 `w:outlineLvl` 大纲层级；
  - 当文档包含大纲时，侧边栏提供「大纲目录 / 文档信息」分段切换，支持 `H1~H6` 缩进展示与点击直达对应正文块。

### 2. 跨格式超链接支持与悬浮目标预览
- **安全超链接识别与内部跳转**：
  - 支持 DOCX 段落/图片、PPTX 文本/形状与 XLSX 单元格中的外部 URL 点击跳转（自动拦截 `javascript:`、`file:`、`data:` 等不安全协议）；
  - 原生支持内部跳转目标：DOCX 块跳转（`#block:<n>`）、PPTX 幻灯片跳转（`#slide:<n>`）与 XLSX 工作表定位跳转（`#sheet:<name>[!<cell>]`）。
- **画布左下角悬浮目标胶囊**：
  - 鼠标悬停在任意链接区域时自动切换手型光标，并在阅读画布左下角展示毛玻璃目标地址胶囊提示，明确区分外部链接与内部跳转。

### 3. PPTX 表格样式级联与非矩形图片遮罩
- **PPTX 表格样式与排版对齐**：
  - 支持按 OOXML 优先级级联 `ppt/tableStyles.xml` 条件样式块、单元格边框（`cellBorders`）、行高下限（`rowHeights`）与四边内边距（`cellPaddings`），文本选中与高亮框同步对齐新内边距与行高。
- **非矩形图片遮罩裁剪与外框描边**：
  - 支持 PPTX 与 XLSX 图片的 `ellipse`、`roundRect`、26 种预设几何（`prstGeom`）及自定义路径（`custGeom`）蒙版裁剪，并支持 `<a:ln>` 外框描边绘制。

### 4. 核心依赖体积优化
- 随 **JZOfficeKit v0.20.0** 替换为自研精简 UTF-16 与 GB18030/GBK 解码器，进一步缩减通用二进制与 `.app` 产物体积。

---

## ⌨️ 常用快捷键速查

| 操作 | 快捷键 |
| :--- | :--- |
| **打开文档** | `⌘ + O` |
| **返回欢迎主页** | `⌘ + W` |
| **导出为矢量 PDF** | `⌘ + E` |
| **全文检索** | `⌘ + F` |
| **查找下一个匹配项** | `⌘ + G` |
| **查找上一个匹配项** | `⌘ + ⇧ + G` |
| **关闭查找栏** | `Esc` |
| **复制选中文本** | `⌘ + C` |
| **全选文档内容** | `⌘ + A` |
| **上一页 / 上一个工作表** | `⌘ + ←` |
| **下一页 / 下一个工作表** | `⌘ + →` |
| **从当前页 / 从头开始演示 (PPTX)** | `⌘ + ↩` / `⌘ + ⇧ + ↩` |
| **演示黑白屏 / 激光笔 / 退出** | `B` / `W` / `L` / `Esc` |
| **放大 / 缩小 / 实际大小** | `⌘ + =` / `⌘ + -` / `⌘ + 0` |
| **切换显示侧边栏** | `⌘ + \` |

---

## 📦 安装与运行

### 方式 1：直接下载使用预编译安装包（推荐）
1. 从下方 Assets 列表中下载 `OfficePeek-0.9.0-macOS.zip`；
2. 解压后将 `OfficePeek.app` 拖入 `/Applications` 应用程序文件夹；
3. 双击即可极速启动。

> [!TIP]
> **温馨提示（macOS 安全拦截处理）**：  
> 若初次打开时提示 *“Apple无法验证‘OfficePeek’是否包含可能危害Mac安全或泄漏隐私的恶意软件”*，这是 macOS 对未公证网络下载文件的默认隔离保护。只需打开终端执行以下命令即可彻底解除拦截：
> ```bash
> xattr -cr /Applications/OfficePeek.app
> ```
> *(该命令用于递归移除文件的 `com.apple.quarantine` 隔离属性，执行后即可正常双击秒开)*

### 方式 2：通过源码构建
```sh
git clone https://github.com/donglua/OfficePeek.git
cd OfficePeek
chmod +x scripts/build-app.sh
./scripts/build-app.sh
open build/OfficePeek.app
```

---

**感谢关注与使用 OfficePeek！如有任何问题或改进建议，欢迎提交 Issue 与 PR 交流！**
