# 同类检索、关联与采用理由

检索日期：2026-12-03。检查本机注册表缓存的 4209 个模块记录名称和描述，并检索
公开 GitHub / Mooncakes 的 `SPK`、`jplephem`、`ephemeris`、`astronomy` 等关键词。
缓存不是完整实时注册表；未检出同范围 SPK 库不能证明绝无竞争项目。提交前后的新增
项目仍应继续核查，不能依名字不同判断功能独立。

候选淘汰：时区方向已有 `tzif-engine`、`moondate` 和 `moonbitlang/x/time`；
HTTP Structured Fields 已有三个 `moon-sfv`/`moon_sfv` 模块；FITS、NRRD、C3D、EDF、
NIfTI、LAS 等也有直接格式实现。本项目没有换名重做这些已找到的方向。

| 相关项目 | 已有能力与本项目关系 |
|---|---|
| [jplephem](https://github.com/brandon-rhodes/python-jplephem) | 本项目的成熟移植来源；已有 SPK 读取与插值，不将其成果说成 MoonBit 原创算法。这里只移植 type 2/3 核心，不宣称上游全部功能 |
| [CSPICE](https://naif.jpl.nasa.gov/naif/toolkit.html) / [Skyfield](https://github.com/skyfielders/python-skyfield) | 广泛、成熟的天文工具；仍适合完整 SPICE/观测计算。本库定位为不能链接 C/Python 运行时的 MoonBit/Wasm 中小型几何求值组件，不宣称性能或科学精度超越 |
| [moonerfa](https://github.com/Juwan-Hwang/moonerfa) | 已有 MoonBit ERFA 移植，提供标准天文基础计算；不把天文计算或地球状态说成空白。本项目处理用户提供的 SPK 二进制数据和中心链，不重做整个 ERFA |
| [skycal](https://github.com/jiujitong/moonbit-skycal) / [MoonSunCalc](https://mooncakes.io/docs/Zh666-lab/moonsuncalc) | 已有日出日落、太阳位置、历法或月相等相关能力；本次检索未确认它们包含 DAF/SPK type 2/3 文件求值，不由此推断其整体能力或质量 |
| [MoonAstroFITS](https://github.com/cosettese/MoonAstroFITS) | 天文数据格式库，存在领域关联；FITS 与本项目的 SPK 标准和解码结构不同，不以同属二进制文件推断完全相同或完全无关 |
| [moonbit-spice](https://github.com/pzq893/moonbit-spice) | 名称相近但实际为电路 SPICE 仿真，经 README 核对，不是本项目的天文 SPK 求值来源 |
| [MoonGeo](https://github.com/ZYK-ai-nb/moon-geo) | 同一维护者已有二维几何与空间索引工程；本项目为新仓库、新实现，未复制其几何、R-tree、GeoJSON、workflow 核心。共同的 CI/文档习惯不作为新功能贡献 |

采用理由是目标平台与数据接入：应用已有 SPK 数据，需要在 MoonBit Native 或
Wasm 中读取并求几何状态，而运行环境不能依赖 CSPICE、Python/NumPy 或系统文件 API。
接口只接收字节与 TDB 时间；真实数据的隔离消费者直接在 Wasm/Wasm-GC/JS 运行。
这是一项可验证的部署约束，不是“换语言即可创新”的论断。

目前没有真实用户采用或性能对比证据。使用完整天文工具链的用户没有被证明需要迁移；
需要 UTC、光行时、参考系旋转或其他 SPK 类型时，应采用成熟工具或另行实现后再声明。
项目价值与选题是否被接受仍由赛事组评审。
