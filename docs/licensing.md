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

## LGPL 复核材料与执行方式

本项目准备按 LGPL 2.1 第 6(a) 节提供完整的对应源码和重建材料：App 自有源码为 MIT，libsmb2 源码及许可证保留原许可。不能仅以“用了动态库”替代这一步。

| 事项 | 工程材料 | 发行前确认 |
|---|---|---|
| 版本和链接方式 | 固定源码校验值、Package.swift、Release 中独立 SMB2Client.framework | 用实际 Archive 的 otool 输出核实；不能拿模拟器产物代替 |
| 许可可访问 | App 内“开源许可”，包含完整 LGPL 和第三方说明 | 无网络时也能打开并完整阅读 |
| 完整对应源码 | 项目 Git 归档、原始 libsmb2/libssh2 源码包、桥接/适配代码、构建脚本和校验清单 | 与分发二进制一一对应，在正式 Release 长期提供；不能只用 7 天 CI 附件 |
| 修改与重建 | 下述源码包重建步骤，使用自己的签名身份 | 实际验证修改后的兼容库能重新构建及签名；不公开官方私钥 |
| 用户协议和商店限制 | LGPL 第 6 节、Apple 分发协议及最终 EULA | 发行负责人/开源法务确认个人修改、调试修改所需的反向工程及签名限制；保留复核结论 |

生成对应源码包（工作区受 Git 管理的文件必须干净，先准备固定依赖）：

~~~bash
python3 scripts/prepare_native_dependencies.py
python3 scripts/package_release_sources.py --output build/release-sources
~~~

输出 `LANCam-project-source.zip`、`LANCam-native-sources.tar.gz`、`release-sources.json`。后者记录提交、文件树、上游来源及 SHA-256。打包仅包含明确列出的源码归档，不收集 build 目录里的日志、证书或录像。OpenSSL 固定二进制的来源、校验值和上游源码入口也会记录。

从源码包重建：

1. 解压项目 ZIP，在项目根目录创建 build/dependencies，将原生源码包中的两个 tar.gz 放入该目录。
2. 安装文档要求的 Xcode，运行 `python3 scripts/prepare_native_dependencies.py`。脚本校验归档，提取源文件并应用仓库中可见的适配。
3. 如需修改 SMB 库，在准备完成后编辑 ios/NativeTransfer/Vendor/libsmb2 中的源代码；保留该库许可证，并随衍生发行提供修改。
4. 用 Xcode 打开工程，选择自己的 Bundle ID 和 Team，重新构建 App。Swift Package 会重新编译并链接独立动态库；不要只替换已签名 App 中的一个文件而沿用失效的原签名。
5. 在自己有权运行的设备上安装和验证。Apple SDK、工具链及签名资格由使用者自行取得；官方开发者私钥不属于应提供的源码材料。

源码构建可行性与 App Store 条款相容性是两项验收。若最终发行安排无法满足 LGPL，不应直接发布该组合；再由维护者决定取得适当授权、替换实现或调整商店版功能。当前没有移除 SMB，也没有把第三方库改为 MIT。

## 参考原文

- [MIT](https://choosealicense.com/licenses/mit/)
- [Apache-2.0](https://www.apache.org/licenses/LICENSE-2.0)
- [libsmb2](https://github.com/sahlberg/libsmb2)
- [GNU LGPL 静态/动态链接说明](https://www.gnu.org/licenses/gpl-faq.html#LGPLStaticVsDynamic)
- [Apple 标准 EULA](https://www.apple.com/legal/internet-services/itunes/dev/stdeula/)
- [Apple 自定义 EULA](https://developer.apple.com/help/app-store-connect/manage-app-information/provide-a-custom-license-agreement)
