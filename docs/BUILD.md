# 本机构建与分发

[← 返回 README](../README.md) · [功能说明](FEATURES.md) · [WebDAV 同步](WEBDAV.md) · [许可与第三方软件](LICENSES.md)

本文面向需要从源码运行、测试或分发 IPA 的开发者。修改代码前请先阅读[开发文档](../DEVELOPMENT.md)；仓库根目录 [AGENTS.md](../AGENTS.md) 提供必须遵循的入口规则。

## 从源码运行

> 下文描述源码构建。已发布安装包与软件源仍按各自的系统要求安装，两个 bundle id 对应不同的数据容器。

使用 Xcode 打开 `NoveliaIOS.xcodeproj`。`Novelia` scheme 面向 iOS 15，链接本地 `Vendor/YueduCoreText`，iOS 15、16 固定用 Readium，iOS 17 起可以选择原生分页。`NoveliaLegacy` scheme 面向 iOS 15（bundle id `cc.novelia.ios.port.ios15`），不链接 YueduCoreText，分页固定为 Readium，同样支持 AZW3／MOBI 导入（链接 CLibMobi）。依赖由 Swift Package Manager 解析，锁定版本见 `NoveliaIOS.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`。本地测试包 `Package.swift` 的平台仍是 iOS 17，与 App 的部署版本分开管理。引擎专项测试在 `Vendor/YueduCoreText` 下运行 `xcodebuild -scheme YueduCoreText-Package -destination "platform=iOS Simulator,id=<UDID>" -parallel-testing-enabled NO test`。修改版引擎与许可文件随项目源码归档，远程依赖归档通过锁文件生成。

### 目录结构

| 目录 | 内容 |
| --- | --- |
| `iOSApp/` | SwiftUI 应用与 EPUB 阅读器 |
| `Sources/NoveliaIOSCore/` | API、模型、论坛 Markdown、TXT 分章与同步合并等不依赖界面的代码 |
| `Tests/` | 单元测试与合成 EPUB 样例 |
| `NoveliaIOS.xcodeproj/` | Xcode 工程 |

两个目标都链接本地 Swift 包 `Vendor/BackupCrypto`，其中包括 Argon2 便携 C 实现。使用 `swift test --package-path Vendor/BackupCrypto` 验证密钥派生和加密封装。

## 测试与排版检查

单元测试、离线回归、App 编译和 EPUB 排版扫描的命令与选择方法见[开发文档 → 构建与验证](../DEVELOPMENT.md#构建与验证)。

Go 下载传输的本机回归运行 `scripts/test_ech_downloads.sh`，通过回环 HTTP 模拟异常并开启竞态检测。修改 Go 接口后使用 `scripts/build_ech_xcframework.sh` 重建真机和模拟器框架。详情见 [NoveliaECH](../Vendor/NoveliaECH/README.md)。

## 手动 Actions 构建验证

`Build iOS IPA` 只接受手动触发（`workflow_dispatch`）。工作流调用 `scripts/build_validation.py`，先检查架构边界、打包规则并运行 YueduCoreText 模拟器测试，再复用本地分发脚本的 `build_unsigned_ipas(..., main_test=True)` 依次编译两个 scheme 并校验 Release 验证代码排除与第三方许可，最终仅打包并校验主版 `Novelia-unsigned.ipa`（核对应用标识、版本、最低系统、未签名状态、许可资源与隐私）。全部成功后，在 `Novelia-unsigned-ipa` artifact 中提供 `Novelia-unsigned.ipa`。该工作流不生成完整对应源码和依赖源码附件，不直接作为分发流程；实际分发使用下述本地发布脚本。

本机可用 `python3 -I scripts/build_validation.py --output build/validation-01` 复现同一验证。每次使用新目录，默认选择可用的 iPhone 模拟器，也可用 `--simulator <UDID>` 指定。离线验证可分别传入 `--packages` 和 `--engine-packages`，两者指向各自与锁文件匹配的 SwiftPM 缓存根目录。任一目标失败均不上传，输出的 SHA-256 仅用于核对验证包。完整包测试、离线回归和对应源码归档仍由本地分发入口负责。

## 本机构建 Release

仅打主版测试包时，使用 `python3 -I scripts/build_local_release.py --main-test --simulator <UDID>`。两个目标仍编译并校验，只有主版生成带 `test` 标识的未签名 IPA，同时生成对应源码、依赖、构建信息和摘要。此选项不能与 `--public-release` 同用。

无需 GitHub Actions 或处理账单即可在 macOS／Xcode 本机构建。先按 [VERSIONING.md](../VERSIONING.md) 设置 Debug／Release 一致的版本与新构建号，再运行：

```sh
python3 -I scripts/build_local_release.py --simulator 'iPhone 18 Pro Max'
```

未提交的开发测试使用 `--allow-dirty`，例如：

```sh
python3 -I scripts/build_local_release.py --allow-dirty --simulator '<模拟器名称或 UDID>'
```

### 缓存、复验与耗时

默认在 `/private/tmp/novelia-build-cache-<用户编号>/<工作区摘要>/` 保留固定的 Release 编译缓存、独立 Swift 包测试工作区及测试编译缓存。每个工作区独立，公私分支不会覆盖彼此；构建和检查使用文件锁避免并发覆盖。缓存可以删除，下次会重新编译；它不是分发产物。

包测试与离线回归仅在源码快照（包括测试、脚本、工程、锁定依赖和文件权限）、命令参数、环境摘要、Xcode/Swift/SDK，以及包测试的模拟器运行时都一致时，复用 24 小时内的成功记录。失败、日志缺失/损坏、源码变化或依赖检出修改均不能作为通过依据；筛选测试不替代完整测试。独立运行 `run_package_tests.sh` 与发布使用同一缓存入口。显式请求结果包时总会执行测试。

需要重新执行检查、但保留增量编译缓存时：

```sh
python3 -I scripts/build_local_release.py --force-checks --simulator '<模拟器 UDID>'
```

需要全新 Release/测试编译与完整检查时：

```sh
python3 -I scripts/build_local_release.py --fresh-build --simulator '<模拟器 UDID>'
```

两种方式仍要求新的输出目录；不会覆盖已发布版本。独立包测试也支持在模拟器参数后添加 `--force-checks` 或 `--fresh-build`。发生同名模拟器歧义时使用 UDID。

`--readium-only` 只限制 Legacy 分页引擎。两个目标都必须链接 CLibMobi，编入 Kindle 转换和整库备份入口。静态库符号在优化后可能不可见，工程检查核对目标成员，两个 IPA 均检查 Kindle 文档打开角色和扩展名声明，Release 检查另行排查 Legacy 可执行文件中的原生分页符号。

Release 编译每次仍调用 Xcode，由其做增量构建；生产验证排除、许可、IPA 版本/完整性/隐私检查及源码配套打包每次实际执行。`BUILD.json` 记录检查是否复用；本机 `TIMINGS.json` 记录阶段耗时，不作为发布附件。复用记录不会替代已构建 App 的检查，也不会复用旧 IPA。

### 脚本做了什么

脚本运行 Swift 包逻辑／排版测试（不运行模拟器 UI 测试）、架构依赖检查与九项离线回归（含认证续期队列与朗读生命周期）、两个 scheme 的 Release 真机构建（`Novelia` 与 `NoveliaLegacy`）、架构验证代码排除检查、原始依赖许可与包内资源核对、IPA 隐私检查，生成两个未签名 IPA、完整对应源码、锁定依赖完整源码／许可（含 Readium 阅读器脚本所用 npm 包的原始发布包，按锁定文件 SHA-512 校验，并补充两项发布包缺失的 TypeScript 原始源码及构建配置）、BUILD.json 和 SHA256SUMS。

### 注意事项

- 开源许可页的 GPL 修改日期（`AboutAndDiagnosticsView.swift` 的 `modifiedDate`）必须等于发布提交的日期，否则脚本拒绝构建。
- Xcode 派生数据默认保存在固定的临时目录缓存中；`--fresh-build` 使用全新目录，成功后删除、失败时保留排查。Release 二进制会记录目标文件路径，`--derived-data` 不得位于用户主目录下，否则 IPA 隐私检查会失败；该参数不能与 `--fresh-build` 同用。
- `Novelia` 与 `NoveliaLegacy` 的 Release 构建依次执行。任一 scheme 失败会中断本次发布：不写 SUCCESS，并留下 FAILED-DO-NOT-DISTRIBUTE。
- 产物位于忽略的 `build/local-releases/<版本>-<构建号>/`；只有出现 SUCCESS 才可分发。两个 IPA 使用同一版本号和构建号。
- 输出目录已存在时拒绝覆盖，源码在构建期间变化也会失败。
- 脚本不修改版本、不提交、不推送、不发布。

## 分发

Release 分发时一并提供两个 IPA、source.tar.gz、dependencies.tar.gz、BUILD.json 与 SHA256SUMS；未签名 IPA 需接收者自行重签。

- `novelia-<版本>-build<构建号>-unsigned.ipa`：iOS 15 起，含 YueduCoreText 原生分页（iOS 17 起可用）与 AZW3／MOBI 转换。
- `novelia-<版本>-build<构建号>-ios15-unsigned.ipa`：iOS 15，bundle id `cc.novelia.ios.port.ios15`。分页只有 Readium，设置里不能切回原生分页；不包含 YueduCoreText，支持 AZW3／MOBI 导入。iOS 16/17 才有的界面控件在 iOS 15 上有降级，见[功能说明](FEATURES.md#ios-15-版本)。

- **公开发行版**：构建另加 `--public-release`，生成指向本版本固定公开 Release 页的 `novelia-<版本>-build<构建号>-source-info.txt`，并纳入 SHA256SUMS；发布公开 Release 时一并上传该 TXT。正式 Release 发布后，同步更新根目录 `sidestore-source.json` 中 `Novelia` 与 `Novelia 15` 的 `versions` 记录（版本号、构建号、发布日期、带版本定位前缀的更新摘要、IPA 下载链接、精确字节大小与 SHA-256）。
- **公开预发布版**：同时使用 `--public-release --public-release-tag v<版本>-rc.<序号>`，源码说明链接到实际候选标签，不指向尚未发布的正式版；保持 prerelease，不设为 Latest。
- **私密测试版**：默认不生成此文件。不要给尚未公开对应源码的私密测试版套用公开版说明。
- **网盘分享**：公开版通过网盘分享时，可仅上传配套 IPA 和 TXT，并在分享说明中提示源码取得方式；须保证对应 Release 的源码、依赖及许可材料完整、免费且持续可访问。

目录中的构建／测试日志仅供本机排障，可能含开发环境路径，不是应用的隐私过滤日志，不作为发布附件。

发布前还需运行以下命令，检查包内是否包含开发者主目录路径或常见凭据特征：

```sh
python3 scripts/verify_release_privacy.py <IPA路径>
```

许可核对说明见[许可与第三方软件](LICENSES.md)。

## API 架构与开发时替换

架构检查还核对两个目标共同需要的业务规则、书库索引与组装源码，避免两端同时漏编。新增文件或调整源码归属时，按[架构演进](../DEVELOPMENT.md#架构演进)更新守卫及其回归用例。

开发时的 API 配置和实现由 `NoveliaApp` / `AppServices` 统一组装，页面与 Store 通过业务服务接口调用。接口、功能实现和维护方法见[开发文档](../DEVELOPMENT.md)，其中也说明功能落点、依赖注入、API/认证替换、本地状态与数据兼容，以及对应验证方式。替换服务器格式需要实现对应服务；认证采用当前 Cookie/JWT 适配，其他认证协议需要相应适配。

## 性能与故障验证

发布脚本包含真实书库 Store 的隔离事务故障回归；性能基线需要单独采集，不随打包脚本自动测量。合成样本、运行命令及真机／真实 WebDAV 验收边界见[性能基线与故障验收](PERFORMANCE.md)。
