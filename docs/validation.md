# 2026-12-03 验证记录

> 本页保留 0.1.0 当时的测试与报名状态。0.2.0 的外部内核、独立 Wasm 模块和复验步骤见[当前验证记录](verification.md)。

工程位于 `D:\CodexProjects\MoonEphem`，独立于十一月 MoonGeo。模块为
`ZYK-ai-nb/moon-ephem@0.1.0`，Git 作者使用该账号的 GitHub noreply 邮箱，公开材料
不含报名电话和私人邮箱。未代提交报名表，未获本项目初审结果，也尚未发布 Mooncakes。

## 本机实际运行

工具链：moonc 0.10.21、Moon CLI 0.1.20261117；Python 对照环境仅在忽略的 `work/dev`，
版本锁定 SpiceyPy 8.4.0（CSPICE N0067）、jplephem 2.24、NumPy 2.5.5。

| 命令 | 实际结果 |
|---|---|
| `moon check --target all --deny-warn` | 通过 |
| `moon test --target wasm --deny-warn` | 22/22，通过 |
| `moon test --target wasm-gc --deny-warn` | 22/22，通过 |
| `moon test --target js --deny-warn` | 22/22，通过 |
| `moon run cmd/demo --target wasm` | 39 段人工 CSPICE 内核，组合位置和速度正常输出 |
| `python scripts/generate_fixtures.py --check` | 两个字节序文件重建与哈希一致，每个 204 组独立状态核对 |
| `python scripts/check_cli.py` | 混合成功/失败、错误类别、结果文件/stdout、大端、损坏输入及退出码验证通过 |
| `python scripts/check_real_kernel.py` | 994 个真实 DE430 状态与 CSPICE 一致，原始字节的 Wasm、Wasm-GC、JS 独立消费者各 1 项循环测试通过 |

994 组包括共享中心、逆向和相同目标、不同层级，以及各段自身的覆盖端点；每组比较
六个分量。有限本机样本中最大位置分量差为 0 km，最大速度分量差约
`1.4210854715202004e-14 km/s`。这是该样本与计算平台的观察，不是零误差或科学精度保证。
阈值分别为 `1e-6 km + 2e-15 * abs(reference)` 和
`2e-12 km/s + 2e-14 * abs(reference)`。

人工数据覆盖 type 2/3、39 段、两条摘要记录、常数多项式与端点。它与真实 DE430
摘录是两套不同输入。后者源码提交与 SHA-256 固定，测试下载失败会失败，不会用人工
数据代替。“408 个人工状态”“994 个实际状态”均不是 408 或 994 个不同单元测试。

## 在真实文件上发现并修复的问题

原 DAF 检查把“文件长度须是 1024 字节整数倍”当作必需条件，真实的 Skyfield DE430
摘录省略了最后未使用填充，因而被误拒绝。现改为核对 8 字节字与所有引用地址的存在，
加入正反回归。CSPICE 固定记录 I/O 本身需补尾零，独立基准仅补零，不改头、描述符
或有效科学数据；MoonBit 与消费者读取原始 9376 字节。没有删除失败目标或改预期值。

原始 DE421 下载向 NAIF 和 JPL 主机尝试失败，未形成验证结果。真实数据验证改用
固定提交、可核验哈希的 DE430 摘录；不声称全量 DE421、超大文件或任意 SPK 已验证。
上游常数多项式导数接口的边界异常也没有拿来指责整个上游，相关数据以 CSPICE
直接段求值为基准。

## 平台与后续确认

本机没有报告 Native 测试通过。[公开提交 7929182 的 CI](https://github.com/ZYK-ai-nb/moon-ephem/actions/runs/47146256390)
已全部通过：moonc `v1.0.0-rc1+3c0520448`、moon `0.1.20261126` 下，Wasm、
Wasm-GC、JS、Linux Native 各 22/22；真实数据的 994 组状态也在四个隔离消费者中
通过，人工数据重建、CLI、README 消费者和四个示例运行均成功。消费者没有运行时
文件读取或 C/Python 依赖，所用真实字节与预期状态在开发时准备后嵌入消费者，再
运行 MoonBit 后端。本机与云端的 Native 证据分开记录。

真实文件入口已单独拆出标准库下载器 `scripts/fetch_kernel.py`，用户运行真实例子不需要
安装 CSPICE 或 NumPy。GitHub 普通 HTTPS 同步曾遇连接重置，后续通过指定账号的 Git
API 校验原始 tree/commit SHA 完全一致后同步，未改写原作者、时间或开发历史。

无使用方接入与性能基准证据，不声称强于现有天文工具。原始日志位于忽略的
`work/validation/`；来源与许可见 [provenance](provenance.md)。

## 2026-12-04 申报重合说明复核

核对三个同领域仓库固定提交的五个公共接口文件、README，以及 moonerfa 的移植进度，
保存路径、提交和 SHA-256。没有运行竞品或进行性能比较；检索不证明生态唯一。
申报书与 README 已明确列出共享能力、jplephem 移植关系、采用条件和不支持的需求，
详见 [逐项对照](related-work.md) 与 [证据索引](overlap-evidence.json)。

本次没有修改生产代码或新增产品能力。实际重跑 `moon fmt --check`、`moon info`、
`moon check --target all --deny-warn` 均通过；Wasm、Wasm-GC、JS 各 22/22。
文件哈希、已跟踪 Markdown 的本地链接及公开材料不含私人联系方式的检查通过。
GitHub 写入前另核对指定登录的账号和用户 ID、仓库归属、origin 与本地作者；
报名材料尚未提交，不将此前其他项目的两次驳回写成本项目的审核经历。
