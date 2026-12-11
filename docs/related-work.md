# 功能重合、移植关系与采用条件

0.2.0 增加了按偏移读取外部 SPK 的[独立 Wasm 模块](wasm.md)、[共同覆盖窗口](coverage.md)和[月地求值示例](observations.md)。这些功能让宿主在没有文件系统接口的环境中也能使用已选定的星历。下文仍按原检索日期和固定提交描述同类项目。没有重新调查的部分不推断其当前能力。

核查日期：2026-12-04。本项目与现有作品在天体位置计算、天文数据读取和跨后端运行上
存在交集。下文区分这些交集与本次交付的具体范围；不以“纯 MoonBit”“能跑 Wasm”
或换一个名字作为独立贡献，也不主张完整天文工具的用户应当迁移。

## 核查范围与证据

前期检查过本机缓存的 4209 条模块名称和描述，并检索公开 GitHub / Mooncakes 的
SPK、jplephem、ephemeris、astronomy 等关键词。缓存不是完整实时注册表，不据此
声称生态空白。此次进一步读取下表三个仓库固定提交的 README 与全部已提交 `.mbti`
公共接口；moonerfa 另外核对移植进度表。文件哈希、接口文件数量和核查结论见
[overlap-evidence.json](overlap-evidence.json)。没有执行这些项目，也没有证明行为等价
或性能优劣；公开接口未包含某能力，只能作为当前核查范围内的观察。

## 逐项承认重合，说明实际边界

| 作品与固定证据 | 已有能力及与本项目的交集 | 本次交付的范围、采用条件与限制 |
|---|---|---|
| [moonerfa README](https://github.com/Juwan-Hwang/moonerfa/blob/7337cd189b688bfc8355ebe16dfba1f07d3b3d1b/README.md)、[公共接口](https://github.com/Juwan-Hwang/moonerfa/blob/7337cd189b688bfc8355ebe16dfba1f07d3b3d1b/src/pkg.generated.mbti)、[进度](https://github.com/Juwan-Hwang/moonerfa/blob/7337cd189b688bfc8355ebe16dfba1f07d3b3d1b/PORTING.md) | 同为成熟天文库的纯 MoonBit 移植，可运行多个后端。该提交声明已移植 80/247 个 ERFA 函数，已有历法、时间尺度等；README 的完整方向包括星历。`epv00`、`moon98`、`plan94` 在进度表中尚未完成，不能把规划误写成已交付 | MoonEphem 不提供上述时间转换，也不移植整套 ERFA。入口是用户提供的 SPK 字节、NAIF 目标/观察者 ID 与 TDB 时间，按文件内系数、覆盖、段优先级和中心链求值。不能因当前未见其 SPK 接口而断言未来不重合；若其后续覆盖相同范围，应重新判断独立价值 |
| [skycal README](https://github.com/jiujitong/moonbit-skycal/blob/420dcd8db7f13f36af7481e92fe01a3eac4a5cf5/README.md)、[公共接口](https://github.com/jiujitong/moonbit-skycal/blob/420dcd8db7f13f36af7481e92fe01a3eac4a5cf5/pkg.generated.mbti) | 已有 `planet_position`、`moon_position`、`sun_position`、日出日落和月相等接口。“计算天体位置”确实重复，普通日月展示已有可选实现。README 说明行星模型采用 JPL 平均轨道要素 | 本项目按外部 SPK 的记录系数求几何位置及速度，允许调用者更换覆盖相应天体和时段的受支持内核；不是内置轨道模型或历法工具。已核查公共接口未见外部 SPK 读取入口。输入数据、坐标、时间和输出目标不同，不能据两份测试或一个误差数值宣称本库全面更准；仅需日月时刻时没有证明应迁移 |
| [MoonAstroFITS README](https://github.com/cosettese/MoonAstroFITS/blob/b84398fe6e5238a264536ccf04e5e021b69645c7/README.md)、[公共接口](https://github.com/cosettese/MoonAstroFITS/blob/b84398fe6e5238a264536ccf04e5e021b69645c7/pkg.generated.mbti) | 同为 MoonBit 天文二进制数据组件，已有 `parse_fits(Bytes)`、图像和二进制表解码。字节解析、校验、标准遵循和开发验证方式相近，这些工程做法不是独占创新 | FITS 的 HDU/图像/表与 SPK 的段描述、时间记录和切比雪夫系数是不同数据契约。MoonEphem 不提供 FITS 读写；它必须实际解析 SPK 并完成数值和中心链查询，不能只靠“另一种天文格式”证明价值 |

另有 [MoonSunCalc](https://mooncakes.io/docs/Zh666-lab/moonsuncalc) 等日月计算项目，不能
把天文领域说成无人覆盖。本轮逐文件接口核查仅覆盖表中三个仓库，未完成整个生态的
源码审计。[moonbit-spice](https://github.com/pzq893/moonbit-spice) 经 README 核对为
电路 SPICE 仿真，不能只因名称相似就当作天文 SPK 实现。

## 最接近的成熟实现就是移植来源

[jplephem](https://github.com/brandon-rhodes/python-jplephem/tree/810ff57244f82bb55624aa201b4a9706419c4800)
本来就能读取 SPK 并求值。MoonEphem 明确采用其成熟 DAF/SPK type 2/3 与 Clenshaw
核心；格式、插值算法和源项目贡献不属于本项目原创。MIT 原许可与作者归属保留，
逐文件移植、改动与未移植部分见 [provenance.md](provenance.md)。

本次工作包括将上述范围适配为不可变 Bytes 和标量接口，统一速度单位、限制资源与
错误行为，并提供单文件目标/观察者中心链查询。中心链规则也依据 SPICE 标准，不当作
新算法。CSPICE 独立生成与求值、真实 DE430 摘录和四后端消费者用于证明适配有效，
测试工程本身不是产品的核心用途。

[CSPICE](https://naif.jpl.nasa.gov/naif/toolkit.html) 和
[Skyfield](https://github.com/skyfielders/python-skyfield) 的功能远超本项目。需要完整
SPICE、观测计算或已有 CSPICE/Python 运行环境时，它们仍是适合的选择；没有证据支持要求
这些用户为本库迁移。与其他 MoonBit 库相比，运行语言和 Wasm 支持本身也不构成差异。

## 哪些需求下才有采用理由

本项目验证的是以下约束同时成立的接入路径，尚无真实使用方采用证明：

1. 应用必须使用外部 SPK 数据，所需段为 type 2/3，目标与时刻确实在内核覆盖内；
2. 求值需要放在 MoonBit/Wasm 组件内，应用不愿或不能引入 CSPICE 原生库或 Python/NumPy 运行时；
3. 应用能自行提供 TDB 时间、匹配的参考系，只需无光行时和像差修正的几何状态。

可复核任务：按 README 下载固定哈希的真实 DE430 摘录，再经 `scripts/query.mjs`
读取原始文件，计算覆盖时刻的地球相对太阳系质心、月球相对地球及火星质心状态。
这演示的是外部文件到查询结果；不是在程序里写死三条轨道，也不是只对自带 mock。
生产库不调用文件、网络或 CSPICE；文件入口与开发对照分别放在库外。

真实数据的 994 组对照和各后端运行证据见 [validation.md](validation.md)。这些结果
仅证明所列样本和路径，不证明任意 SPK 兼容、科学精度优越、性能领先或生态唯一。
当前不支持其他 SPK 类型、跨文件内核池、UTC 转 TDB、光行时、像差与参考系旋转。

## 同账号工程与未完成事项

[MoonGeo](https://github.com/ZYK-ai-nb/moon-geo) 是同一维护者的二维几何和空间索引
工程。MoonEphem 是新仓库、新实现，未复制其几何、R-tree、GeoJSON 或 workflow 核心。
复用的身份校验、Git 同步思路及 CI/文档习惯属于开发工具，不作为本项目产品贡献。

目前没有真实接入方反馈、完整大内核验证或性能比较，也没有本项目初审结果。
上述差异供评审核查，是否足以构成有价值的生态移植由赛事评审判断；后续发现同范围
实现应补充披露并评估合作或扩展，不能靠文案回避实质重复。
