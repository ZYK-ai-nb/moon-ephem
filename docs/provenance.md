# 标准、移植范围与许可

本项目是有明确范围的成熟实现移植与 MoonBit 适配，不将 SPK、切比雪夫多项式或
Clenshaw 算法当作原创。主体采用 MIT，完整保留 jplephem 许可和原作者归属。

上游为 [brandon-rhodes/python-jplephem](https://github.com/brandon-rhodes/python-jplephem)，
固定提交 `810ff57244f82bb55624aa201b4a9706419c4800`。实际参考文件及哈希见
[upstream.json](upstream.json)，原许可见 [LICENSE-jplephem](../LICENSE-jplephem)。

| 上游或标准 | 采用范围 | 适配与限制 |
|---|---|---|
| jplephem `daf.py` | DAF 头、字节序、摘要与名称记录、字地址 | 改为 MoonBit immutable Bytes，增加边界、指针一致性、元数据重叠、循环及资源限制；不移植 Python mmap、文件 I/O、注释提取或 DAF 写入 |
| jplephem `spk.py` 的 Segment / `_data` / `generate` | type 2/3 数据目录、Clenshaw 求值与解析导数 | 改为标量接口与按需系数读取；输出统一 km、km/s，type 3 使用文件内速度系数；不移植 Python 数组广播、type 9 或整个 Skyfield |
| [NAIF SPK Required Reading](https://naif.jpl.nasa.gov/pub/naif/toolkit_docs/C/req/spk.html) | SPK2/3 结构、单位、时间、段优先级 | 增加单文件中心链组合；无光行时、像差或参考系旋转 |
| [NAIF DAF Required Reading](https://naif.jpl.nasa.gov/pub/naif/toolkit_docs/C/req/daf.html) | ND=2/NI=6 与现代 IEEE 架构 | 不声明读取 legacy NAIF/DAF、其他架构、CK/PCK 或任意 DAF |
| CSPICE / SpiceyPy 8.4.0 | 测试内核生成和独立数值基准 | 只在 Python 开发环境使用，不复制其 C 源码，不将其二进制带入 MoonBit 运行库 |
| jplephem 2.24 / NumPy 2.5.5 | 第二独立读取与数值比较 | 仅开发依赖；上游常数多项式导数接口出现异常的场景用 CSPICE 直接段求值验证，未当作 MoonBit 库的失败或整体竞品质量判断 |
| Skyfield 固定提交的 DE430 摘录 | 真实 JPL 系数与跨中心查询 | 来源及哈希见 [real-excerpt-source.json](../testdata/real-excerpt-source.json)，下载到忽略目录，不重新发布该内核 |

原始摘录为 9376 字节，缺少无用的最后物理记录填充。MoonBit 直接读原始字节；
测试 CSPICE 侧仅追加零填充以适配其固定记录 I/O，所有描述符、有效字和科学数据保持
不变。这一适配在验证脚本中明示，不以改系数、缩窄测试范围或替换预期结果掩盖差异。

`testdata/synthetic-*.bsp` 是本项目通过 CSPICE 写入的人工轨迹，生产者为 ZYK-ai-nb，
文件内有相应注释。大端转换后也由 CSPICE 和 jplephem 读取核验。它们不是实际航行或
观测结果。生成的字节常量和数值样本不计为核心实现规模。

NAIF 的[使用规则](https://naif.jpl.nasa.gov/naif/rules.html)区分 Toolkit 与数据内核。
项目不镜像或分发整个 Toolkit；科学测试数据仅按标明来源下载使用，人工内核由本项目
生成并注明身份。不将 NASA/JPL 的存在表述为对本项目的认证或背书。

## 0.2.0 新增材料

DE421 来自 [skyfield-data 7.0.0](https://pypi.org/project/skyfield-data/7.0.0/) 数据包中的 `skyfield_data/data/de421.bsp`。获取脚本从 Python 文件服务或清华镜像取回同一 wheel，校验整体和内核两层 SHA-256，只解出该数据文件。脚本不执行 wheel 代码。wheel、DE421、DE430 和外部科学计算依赖均留在本地开发目录，不随库发行。哈希、版本和文件大小在 [获取脚本](../scripts/fetch_de421.py)中固定。此前直接访问 JPL 下载站未成功，本次通过数据包取得了完整 DE421。

DAF 注释读取按 [NAIF DAF 文档](https://naif.jpl.nasa.gov/pub/naif/toolkit_docs/C/req/daf.html)实现，另用 CSPICE `dafec` 核对。两分量计算、时段规划、范围调度、视线求值和 Wasm 宿主适配由本工程编写。添加的单文件类型 2/3 求值仍沿用前述 jplephem 移植范围。经典数值计算方法不作为原创数学算法申报。

`scripts/check_precision.py` 用项目自建的 18 段多项式与 Python 标准库 Decimal 检查高阶计算，`testdata/lunar-month.json` 只含手写查询。开发脚本生成的参考向量、临时下游工程和缓存未打入发行包。生成的 `.mbti` 来源为本工程的公开接口。CI 通过引用调用 GitHub Actions，发行包中保留根 MIT 许可与 jplephem 原许可。

独立 Wasm 离线包由 `scripts/build_portable.py` 编译，附有项目 MIT 许可、LICENSE-jplephem、编译所用 moonbitlang/core 的 LICENSE-core 与 NOTICE-core。它只含两份人工 SPK 数据。真实星历由开发者在本机按需获取。

开发使用 AI 辅助。维护者需解释二进制布局、TDB 与 UTC 的区别、切比雪夫导数的时间
缩放、type 3 的编码速度、优先级与中心链，以及上述验证覆盖范围。
