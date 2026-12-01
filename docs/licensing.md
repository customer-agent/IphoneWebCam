# 许可证与商业使用

## 项目自身

项目自有源码和随附文档/资源按根目录 [MIT License](../LICENSE) 分发，已有单独许可声明的第三方内容除外。
允许使用、修改、销售和再分发，也允许闭源衍生；须保留相应版权及许可声明。

因此，官方 App 可以在 App Store 收费或提供商业服务，其他开发者也可以依法开发商业衍生版本。
许可证不是排他经营权，也不代表官方背书。发行自己的产品时应使用清楚区分的名称和身份，避免使用户误认其为官方发行。
项目接受贡献后，贡献者仍持有其贡献的权利；不能假定维护者获得任意改为专有许可的权利。

Apache-2.0 同样允许商业衍生，增加明确的专利授权、变更声明和 NOTICE 处理等要求；它不提供“禁止别人改名销售”的保护。
GPL 的同许可源码要求也不等于禁止商用。本项目选择 MIT，是为了允许使用和商业衍生，而不是限制竞争。

## 运行依赖

| 组件 | 本仓库使用方式 | 许可及发行要点 |
|---|---|---|
| libsmb2 7.0.0 | 独立动态 SMB2Client.framework | LGPL-2.1-or-later；保留许可、提供相应源码及修改/重新链接所需材料 |
| libssh2 固定修订 | 独立动态 SSH2Client.framework | BSD-3-Clause；保留版权和许可，记录本地头文件适配 |
| OpenSSL 3.6.5 / 包装版本 3.6.5000 | 固定校验值的 Apple XCFramework | Apache-2.0；保留许可证及适用通知，审查发行包内材料 |
| FFmpeg / FFprobe | 可选 Linux 接收端调用系统程序 | 许可证取决于实际构建选项；分发包含它们的容器时也需检查对应发行义务 |
| Apple SDK / 系统框架 | 平台组件 | 不由本项目 MIT 重新授权 |

固定源码、校验值和构建步骤见 [SMB](uploads/smb.md)、[SFTP](uploads/sftp.md)、
[scripts/prepare_native_dependencies.py](../scripts/prepare_native_dependencies.py) 和
[Package.swift](../ios/NativeTransfer/Package.swift)。
完整第三方许可位于 [ThirdPartyNotices.txt](../ios/LANCam/ThirdPartyNotices.txt)，并作为 App 资源打包。

MIT 不覆盖或撤销第三方许可证。动态链接也不自动免除随 App 分发 LGPL 库时的源码提供等义务。
CI 同时打包项目源码与已校验的原生源码归档；正式版本需要长期保留匹配版本的材料。

## App Store 发行

源码许可证、App 最终用户协议、Apple 开发者分发协议和第三方许可是不同层次。
Apple 支持自定义 EULA；默认 EULA 也包含对开源组件许可的例外，但这不等于所有 LGPL/GPL 分发组合都已满足要求。

本项目尚未完成针对 App Store 实际发行方式的 LGPL 复核。
发行前需要核验源码获得方式、修改/重新链接权利、签名限制和 EULA 的关系。
若选定的发行方式不能满足条件，应选择明确覆盖该用途的替代依赖或取得必要授权；不能自行把 libsmb2 改标 MIT。
具体发行方案建议由熟悉开源许可与 App Store 的专业人员复核。

## 参考原文

- [MIT](https://choosealicense.com/licenses/mit/)
- [Apache-2.0](https://www.apache.org/licenses/LICENSE-2.0)
- [libsmb2](https://github.com/sahlberg/libsmb2)
- [GNU LGPL 静态/动态链接说明](https://www.gnu.org/licenses/gpl-faq.html#LGPLStaticVsDynamic)
- [Apple 标准 EULA](https://www.apple.com/legal/internet-services/itunes/dev/stdeula/)
- [Apple 自定义 EULA](https://developer.apple.com/help/app-store-connect/manage-app-information/provide-a-custom-license-agreement)
