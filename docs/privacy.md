# 隐私审计与声明维护

这里记录当前源码的实际数据流和声明依据。面向使用者的简明说明在 App 设置中的“隐私说明”；正式商店隐私政策还需填入实际发布者和联系渠道。

## 数据流

| 数据 | 保存或传输位置 | 开发者是否接收 |
|---|---|---|
| 录像及文件元数据 | App 本机目录，随后传到使用者自行配置的服务器或授权的阿里云盘 | 当前源码没有开发者云服务，不接收 |
| 云盘账号 ID/昵称及 drive/目录 ID | 本机配置；授权和上传请求关联平台账号 | 维护者不接收；云盘服务商处理其账号下的视频与元数据 |
| 地址、用户名、录制参数、SSH 指纹 | App 自己的本机配置；用户名用于目标服务认证 | 不接收 |
| 密码、令牌 | 本机钥匙串；用于目标服务认证 | 不接收 |
| 剩余磁盘空间 | 本机判断能否继续录制或合成 | 不传出设备 |
| 广告 ID、位置、通讯录、音频 | 当前不读取 | 不接收 |
| 诊断 | 本机状态提示；可选接收服务有脱敏日志 | App 没有自动遥测或崩溃上传 |

目标服务管理员可访问其服务收到的数据，并可能记录来源 IP。私有 NAS 不等于公共云；发布者如果增加托管接收端、广告、统计或客服上传，需要重新核对整张表、隐私清单和 App Privacy。

阿里云盘接入增加了持续上传到第三方云服务的数据流。App 清单声明 Photos or Videos 与 User ID，用途为 App Functionality、关联用户身份、不用于跟踪。它描述获授权云盘保存录像并关联平台账号，不表示项目维护者收到这些内容。账号昵称只在本机显示，App 不收集云盘密码，也没有增加云盘 SDK 或授权中转服务器。

默认构建尚未配置云盘应用，但发布模板已包含这项数据声明，避免启用 App ID 后沿用旧版空声明。正式分发时，须按实际启用的功能、平台合作条款和服务商的数据保留/日志行为复核，不能直接宣称“无数据收集”。普通用户一次授权后的持续上传不是低频、逐次自愿提交的可选披露场景。平台日志中的 IP 等信息是否另有用途，应在应用申请及最终隐私政策中确认。

云盘授权码、PKCE verifier 与 state 仅在当次登录内存中使用；AccessToken 只存钥匙串，上传进度 JSON 不含令牌或签名 URL。退出登录清除本机令牌，平台侧撤销和远端删除由用户在阿里云盘完成。公开云盘资格、回调验收与政策复核是 [开放登录前的条件](uploads/cloud-drives.md)。

## Required Reason API

| 归属 | 代码及用途 | 当前声明 |
|---|---|---|
| App | `Models.swift` 的 `UserDefaults.standard`，只读写本 App 的 camera.settings | UserDefaults / CA92.1 |
| App | `Models.swift` 和 `MovieAssembler.swift` 的 systemFreeSize；空间不足时停止录像或拒绝合成，保留待传文件 | DiskSpace / E174.1 |
| SMB2Client | 固定 libsmb2 7.0.0 的实际编译文件；smb2_stat 等读取的是远端协议信息，不是本机 stat | 未发现需声明的本机 API |
| SSH2Client | 固定 libssh2 与 LANCamSocket；计时使用 clock_gettime | 当前已核对的 Apple 清单不包含 clock_gettime；未发现其他需声明的本机 API |
| OpenSSL.framework | 固定 3.6.5 二进制包含 stat/fstat/lstat；上游 Apple 清单对本机文件元数据声明 FileTimestamp | 使用同版本上游的 C617.1 声明，放在框架自身根目录 |

App 的文件大小读取使用 fileSizeKey；当前没有直接读取 creationDateKey/contentModificationDateKey，也没有 stat/fstat 等本机 C 调用。不要因为存在“文件”功能就任意加入 FileTimestamp 理由。

原生库审计同时检查准备后的源文件和实际 Release Mach-O。包装版本 3.6.5000 的清单为空，因此构建末尾用 OpenSSL 3.6.5 自身的 os-dep/Apple/PrivacyInfo.xcprivacy 补齐嵌入框架的声明；不修改依赖缓存和加密实现。签名构建在修改元数据后重新签名并验证该框架。该适配及原始文件随项目源码提供。

[上游清单](https://github.com/openssl/openssl/blob/openssl-3.6.5/os-dep/Apple/PrivacyInfo.xcprivacy) · [包装包问题记录](https://github.com/krzyzanowskim/OpenSSL/issues/256)。

未使用 Required Reason API、跟踪或收集开发者数据的库，不需要凭空填写理由。如果后续库开始使用这些 API，清单须放在该可执行文件所属的 bundle；不能借用 App 的清单。

App 清单位于 [PrivacyInfo.xcprivacy](../ios/LANCam/PrivacyInfo.xcprivacy)，已加入资源构建阶段。检查：

~~~bash
python3 scripts/check_privacy.py
python3 scripts/check_privacy.py --app build/device/Build/Products/Release-iphoneos/LANCam.app --report build/reports/privacy-audit.json
~~~

构建脚本自动检查清单、文档打包、原生库清单及已知 C 符号的变化。符号扫描不能覆盖所有 Objective-C/Swift 调用、动态查找或数据用途，不能代替源码审查和 Xcode 的 Privacy Report。依赖升级需要重新核对官方 API 清单与所有编译进去的代码。

## 正式发行时

1. 在 Xcode Organizer 为实际 Archive 生成 Privacy Report，核对各 bundle；保留报告和对应提交。
2. 将 App 内说明扩展为公开隐私政策：发布者、联系地址、处理目的、接收方、权限、保留/删除方式、更新日期。说明钥匙串项可能在卸载后保留，远端录像不会随卸载删除。
3. 用真实产品的数据流填写 App Store Connect 的 App Privacy；不自行添加没有代码依据的收集项目，也不遗漏未来的官方服务。
4. 在 App Store Connect 填写可公开访问的 Privacy Policy URL，并在 App 中保留可访问入口。
5. 每次引入 SDK、云端或收费功能后重新核对；新清单必须随新构建提交。

官方依据：[Required Reason API](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)、[API 类别和理由](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)、[App Privacy](https://developer.apple.com/app-store/app-privacy-details/)。
