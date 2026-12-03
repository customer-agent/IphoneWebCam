# App Store 发行流程

本页是发布者的执行入口；贡献者从 [CONTRIBUTING.md](../CONTRIBUTING.md) 开始。工程支持本地 Release Archive 和自动检查，实际商店发行还需要账号、许可复核及产品验收。

## 执行顺序和验收条件

| 阶段 | 已提供的工程能力 | 负责人下一步 | 完成条件 |
|---|---|---|---|
| 1. 源码与贡献入口 | MIT、第三方说明、唯一文档入口、CI | 维护者检查 PR 和对应 CI | 主干可编译，无迁移占位文档或失效链接 |
| 2. LGPL 分发 | 源码包、版本/校验清单、构建步骤、App 内许可入口 | 发行负责人/开源法务核对第 6(a) 节、最终 EULA、Apple 分发及签名限制 | 对实际发行方式留下明确结论；匹配源码包长期可下载 |
| 3. 隐私 | App 清单、原生库审计检查、离线隐私说明 | 发布者确认最终数据流、联系方式与政策网址，复核 Xcode Privacy Report | Archive 中声明完整；App Privacy 与实际服务一致 |
| 4. 签名和归档 | 本地 unsigned/signed Archive 命令、导出配置生成 | 账号持有人开通付费会员，确定 Team、Bundle ID 和版本 | 成功导出分发包并验证签名；无开发/调试授权残留 |
| 5. TestFlight | CI 和本地检查 | 完成加密问卷，上传确定版本；内部设备验收后再邀请外部测试 | 构建处理通过；实际网络、NAS、长时间录制和中断场景通过 |
| 6. 商店提交 | 下方素材/信息清单 | 发布者确认区域、价格、合规信息和审核说明 | 所有前置项通过，再提交审核；发布方式优先手动控制 |

当前阶段 2 的商店条款结论、阶段 3 的发布者信息和阶段 4 的付费签名身份必须由实际发行安排确定。工程检查通过不自动表示这些事项完成。

## 1. 固定提交与源码材料

从 CI 通过的提交构建，保留对应源码与许可证：

~~~bash
python3 scripts/prepare_native_dependencies.py
python3 scripts/check_repository.py
python3 scripts/check_privacy.py
python3 scripts/package_release_sources.py --output build/release-sources
~~~

受 Git 管理的工作区必须干净。检查 release-sources.json 的提交和 SHA-256，与发行 Archive 一起保存；正式版本创建实际版本标签并发布长期有效的源码附件。CI 附件只保留 7 天，不能替代正式来源。

详细复核与修改重建步骤见 [许可证说明](licensing.md#lgpl-复核材料与执行方式)。不能发布未复核的 LGPL/App Store 组合，也不能擅自移除 SMB 或改变第三方许可来跳过复核。

## 2. 隐私与数据处理

按 [隐私审计](privacy.md) 逐项核对：App 和每个非系统动态库、最终数据接收方、日志、SDK、权限以及保留/删除方式。在 Xcode Organizer 对实际 Archive 生成 Privacy Report。

在商店提交前确认：

- 发布者真实名称、有效联系渠道、公开 Privacy Policy URL、支持网址。
- 最终产品是否仍只把录像发送给使用者指定的服务，开发者及 SDK 供应商是否能够接收任何数据。
- 启用阿里云盘前完成 [云盘真实验收](uploads/cloud-drives.md)，确认自有应用权限、回调 URI 和平台政策；百度/夸克尚未实现，不写入可用功能清单。
- App Store Connect 的 App Privacy 与 App 内说明保持一致。不要把“无跟踪”“无数据收集”“不上传视频”混为一谈。
- 相机、局域网用途文案与实际行为一致。当前无麦克风、位置、相册或通讯录功能。
- 本项目允许用户配置局域网 HTTP，Info.plist 的 ATS 放宽需在审核说明中解释；公网 WebDAV 应使用可信 HTTPS，不能把传输未加密描述为端到端加密。

## 3. 正式签名和 Archive

免费 Personal Team 可用于本机开发测试，不能代替 App Store 分发资格。账号持有人需要付费 Apple Developer Program，并在 Xcode 登录对应团队；个人/组织发布者身份由账号持有人选择。证书私钥、密码、验证码和签名配置留在本机。

当前核对日期：2026-12-01。Apple 已要求上传使用 Xcode 26 / iOS 26 SDK 或更新版本；其提交页面预告 2027 年 4 月起使用 iOS 27 SDK 并以 iOS 15 为最低版本。每次发行前重新检查官方要求。商店构建命令使用 iOS 15 最低版本，工程默认 iOS 13.6 的自签兼容路径继续保留；它们不是同一个安装包。

先验证不依赖付费账号的归档（不会安装到手机或上传）：

~~~bash
python3 scripts/archive_app_store.py --build-number 7
~~~

输出在 build/store/，包括 Archive、构建日志和隐私检查结果。未签名 Archive 不能直接安装或提交。

开通会员并确认唯一 Bundle ID 后，在 Xcode 的 Signing & Capabilities 选择付费团队；注册 App ID，创建 App Store Connect 记录。不要将 com.example.LANCam 用作正式产品标识。用本机环境变量或命令参数指定团队和标识：

~~~bash
# LANCAM_TEAM_ID 和 LANCAM_BUNDLE_ID 由你在本机设置。
python3 scripts/archive_app_store.py --signed --build-number 8
xcodebuild -exportArchive -archivePath build/store/LANCam-8-signed.xcarchive -exportPath build/store/export -exportOptionsPlist build/store/ExportOptions.plist -allowProvisioningUpdates
~~~

脚本生成的导出配置使用 destination=export，仅导出本机文件。Archive 的自动签名可能仍是开发身份；必须检查最终导出的 IPA，而不是只看到 Archive 成功就认为分发签名完成。Xcode Organizer 的 Distribute App / App Store Connect / Validate 也可完成最终校验。

导出验收：Apple Distribution 身份与所选团队一致；描述文件匹配正式 Bundle ID，get-task-allow 为 false；所有嵌入框架签名有效；版本/构建号唯一；资源中包含隐私清单和许可文本。必要的 Apple Distribution 证书及分发描述文件由 Xcode 为已授权团队管理，私钥不上传 GitHub。

确认下面的许可、隐私和产品事项后，再使用 Organizer 上传到 App Store Connect。上传和提交审核是独立步骤；上传构建不会自动证明许可合规或自动完成上架。

## 4. 加密与商店信息

App 使用 OpenSSL、SSH/SFTP 及 SMB 加密。根据最终二进制和发行地区填写 Export Compliance 问卷，确认标准算法、豁免条件及是否需要文档；未经确认不把 ITSAppUsesNonExemptEncryption 直接写成 false。如果 Apple 要求材料，先补齐再进入 TestFlight/审核。

| 信息 | 需要准备 |
|---|---|
| 发布者与产品 | 正式名称、Bundle ID、版权主体、支持网址、联系邮箱 |
| 隐私和协议 | 公开政策网址、App Privacy、经复核的 EULA/开源例外及对应源码入口 |
| 产品页 | 简介、描述、关键词、按实际支持设备制作的截图、年龄分级、准确的无障碍声明 |
| 审核说明 | 前台录制限制、无音频、用户自备 NAS、实际启用的上传方式及审核人员可完成的测试步骤 |
| 演示服务 | 如审核需账号，在受控服务使用可轮换测试凭据；仅提交审核备注，不写公开仓库 |
| 商业与区域 | 免费/付费/IAP 方案、所需协议/银行税务、发行地区；中国大陆按适用要求核对 APP 备案等信息 |

本次工程准备不替用户选择价格、商店地区或法律主体。对外发布前，先核对可供用户审阅的具体产品信息和构建。

## 5. TestFlight 与发布验收

以正式候选构建验证：长时间录制/发热/电量、前后台与锁屏中断、断网和恢复、服务器满盘/手机低空间、凭据失效、SSH 主机密钥变化、实际 NAS 的 WebDAV/SMB/SFTP、深浅色/旋转/大字体和 VoiceOver。检查文件可完整播放且待传队列正确归零；失败时源文件被保留。

使用合成内容或经授权的测试录像。公开仓库只记验证范围和构建版本，不上传个人视频、原始设备诊断或服务器凭据。iPhone 7 / iOS 13.6 的自签回归不能代替现代商店构建验收，也无需为准备商店版升级该手机。

全部前置项完成后提交审核；通过后按照发布者确认的方式发布。更新 CHANGELOG 与版本标签，长期保存对应源码、依赖、许可、二进制校验及发行记录。

官方入口：[当前/后续 SDK 要求](https://developer.apple.com/app-store/submitting/)、[已生效的 SDK 26 要求](https://developer.apple.com/support/upcoming-requirements/requirement-20260428a)、[Developer Program](https://developer.apple.com/programs/enroll/)、[App Store Connect 帮助](https://developer.apple.com/help/app-store-connect/)、[加密合规](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance)、[自定义 EULA](https://developer.apple.com/help/app-store-connect/manage-app-information/provide-a-custom-license-agreement)。
