# OfficePeek v0.10.0

## 亮点
- 新增 PDF 阅读：PDFKit 连续滚动、缩放、页码跳转与文本选择复制。
- PDF 全文搜索：高亮全部命中，支持上一个/下一个定位。
- 加密 PDF 可输入密码解锁后阅读。
- 旧格式 doc/xls/ppt 及 Office 解析失败的文档自动降级为系统 QuickLook 预览，并可一键用默认应用打开。
- 底层对齐 JZOfficeKit v0.21.1，应用体积进一步减小。

## 下载
- 下载 OfficePeek-0.10.0-macOS.zip，解压后将 OfficePeek.app 拖入「应用程序」。
- 本包为 ad-hoc 签名、未公证；若提示已损坏或无法打开，在终端执行 `xattr -cr /Applications/OfficePeek.app` 后再打开。
- 附 .sha256 校验文件，可用 `shasum -a 256 -c` 核对下载完整性。

## 已知限制
- PDF 不提供大纲目录与缩略图侧边栏。
- 大型 PDF 全文搜索为同步执行，命中很多时可能短暂卡顿。
- 旧格式 doc/xls/ppt 为系统预览模式，不支持结构化搜索与定位。
- 本版 PDF 与旧格式尚未经真机样本逐项验证，遇到打不开的样本欢迎提 issue 附文件类型与 macOS 版本。
