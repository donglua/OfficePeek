# OfficePeek v0.11.0

## 亮点
- Office 文档全文搜索新增结果列表：DOCX / XLSX / PPTX 的每条命中按语义位置（DOCX 正文/页眉/页脚与块序号、PPTX 页码、XLSX 工作表与单元格）展示上下文摘要，点击任意一条直接定位并高亮，不必再逐条翻找。
- 底层对齐 JZOfficeKit v0.23.0：搜索命中补齐语义锚点，解析限额收敛为可配置类型，DOCX 显式换行段落排版修复。
- 修复欢迎页格式筛选：PDF 与系统预览文件不再混入 DOCX / PPTX / XLSX 的筛选结果，筛选与计数口径一致。

## 下载
- 下载 OfficePeek-0.11.0-macOS.zip，解压后将 OfficePeek.app 拖入「应用程序」。
- 本包为 ad-hoc 签名、未公证；若提示已损坏或无法打开，在终端执行 `xattr -cr /Applications/OfficePeek.app` 后再打开。
- 附 .sha256 校验文件，可用 `shasum -a 256 -c` 核对下载完整性。

## 已知限制
- PDF 不提供大纲目录与缩略图侧边栏。
- 大型 PDF 全文搜索为同步执行，命中很多时可能短暂卡顿。
- 旧格式 doc/xls/ppt 为系统预览模式，不支持结构化搜索与定位。
- 搜索结果列表为本版新增交互，未经大批量真机样本验证，遇到定位不准的样本欢迎提 issue 附文件类型与 macOS 版本。
