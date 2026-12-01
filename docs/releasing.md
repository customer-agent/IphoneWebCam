# 发行准备

本仓库具备源码、自动化构建和基础真机验证；尚不是已完成 App Store 上架准备的发行包。
MIT 开源不等于 App Store 已批准。以下事项应按实际发行版本逐项完成。

## 当前仍需完成

| 事项 | 现状与下一步 |
|---|---|
| LGPL 分发复核 | libsmb2 动态链接、许可文本和源码构建步骤已具备；实际商店分发条款和重新链接方案仍需复核 |
| 隐私清单 | App 使用 UserDefaults 和设备剩余空间 API；需要为 App 和每个原生动态库完成实际 API 审计及匹配的 PrivacyInfo.xcprivacy |
| 用户隐私说明 | 目前无广告/统计 SDK，视频发送到用户配置的服务；须按最终产品、服务和数据处理方式填写 App Privacy，并提供公开隐私政策 URL |
| 加密申报 | 包含 OpenSSL、SFTP 和 SMB 加密；根据实际构建及发行地区处理出口合规，不能随意填“无加密” |
| 商店构建 | 使用提交时 Apple 接受的工具链、分发签名、Bundle ID、版本号和 Archive；保留旧系统自签路径与现代商店构建的区别 |
| 产品验收 | 实际 NAS/网络、长时间录像、发热、锁屏和中断恢复、磁盘满、密码过期、无障碍及支持机型 |
| 商业配置 | 官方发布者、产品名称、支持网址、收费/IAP/订阅、用户协议和服务条款另行配置 |
| 许可可访问性 | 核对归档内所有许可/NOTICE，并在发行产品中提供用户可访问的开源声明入口 |

不要为了消除上传警告而填写不符合实际用途的隐私 API 理由。
原生库需要独立审计，不能认为在 App 主包中放一个清单就覆盖了所有动态库。
引入统计、崩溃上报或云服务后，要重新检查隐私声明和日志规则。

## 源码版本发布流程

1. PR 合入前，检查对应提交的 CI；确认没有凭据、真实录像或私人设备诊断。
2. 更新 CHANGELOG，确认 MARKETING_VERSION 与 CURRENT_PROJECT_VERSION 的用途；只为真实发布创建版本标签。
3. 从确定的提交构建，记录工具链、系统范围、依赖版本和实际验证结果。
4. 长期保存对应项目源码、原生依赖源码、补丁/桥接代码、构建脚本、许可/NOTICE及二进制校验值。
5. 源码发布和 App Store 提交分别进行；未签名 CI App 不是可直接安装的发行包。
6. 不将开发证书、描述文件、Apple 凭据或测试服务器配置加入 Release 附件。

本轮仓库整理不创建 App Store 记录、不上传构建、不配置收费，也不宣称已通过上述待办。

参考：[Apple 隐私 API 说明](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)、[Apple App Store Connect 帮助](https://developer.apple.com/help/app-store-connect/)。
