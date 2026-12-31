# OfficePeek v0.11.2

## 亮点
- 底层对齐 JZOfficeKit v0.23.2：批注接口补齐 macOS C-ABI 导出、XLSX 条件格式（数据条 / 色阶）解析期求值、预览加载代次守卫。
- 稳定性修复一批：启动多文件打开合并与参数校验、最近文件符号链接别名合并与损坏历史恢复、缩略图缓存治理、PDF 异步加载与解锁生命周期、演示模式多项修复。
- 发布包拆分为独立双架构包（arm64 / x86_64），并加强打包签名校验。

## 下载
- Apple Silicon Mac 下载 `OfficePeek-0.11.2-macOS-arm64.zip`，Intel Mac 下载 `OfficePeek-0.11.2-macOS-x86_64.zip`；解压后将 OfficePeek.app 拖入「应用程序」。
- 本包为 ad-hoc 签名、未公证；若提示已损坏或无法打开，在终端执行 `xattr -cr /Applications/OfficePeek.app` 后再打开。
- 附 .sha256 校验文件，可用 `shasum -a 256 -c` 核对下载完整性。

## 已知限制
- PDF 不提供大纲目录与缩略图侧边栏。
- 大型 PDF 全文搜索在后台执行，超大文件仍需等待索引完成。
- 旧格式 doc/xls/ppt 为系统预览模式，不支持结构化搜索与定位。
- 搜索结果列表为 0.11.0 新增交互，未经大批量真机样本验证，遇到定位不准的样本欢迎提 issue 附文件类型与 macOS 版本。
