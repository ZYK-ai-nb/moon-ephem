# MoonEphem

MoonEphem 从外部 SPK 星历计算目标相对观察者的几何位置和速度。可以交给它完整的星历，也可以让 Wasm 模块只向宿主请求用到的字节范围。

## 安装和快速验证

在使用方的 MoonBit 工程运行 `moon add ZYK-ai-nb/moon-ephem@0.2.3`，再按[库调用示例](README.mbt.md#run-the-library)导入。若已下载本仓库，可在根目录运行 `moon run cmd/demo --target wasm`。示例读取随库提供的人工内核，打印 39 个段及组合状态，无需联网下载星历。

0.2.3 修正了 0.2.2 的独立安装检查目录，星历读取、求值和误差容限沿用 0.2.1。运行 `python scripts/check_readme.py --registry`，检查注册表版本和 5 个独立工程示例。仓库本身的 91 项测试另行运行。

0.2.1 修复了超长十进制零时间被误拒的问题。编号仍限定为不超过 4096 个字符的精确 Int32，实数时间会拒绝下溢成零的非零值。[原申报书](docs/申报书.md)记录初审时的进度，当前功能和复验步骤见[验证记录](docs/verification.md)。

**无需下载星历的演示**　运行 `python scripts/build_portable.py` 构建 `work/moon-ephem-wasm.zip`。在任意目录解压后，用 Node.js 22 或更新版执行 `node scripts/wasm-demo.mjs testdata/synthetic-le.bsp 399 0 0`。示例使用人工数据，位置第一分量为 122.32 km。也可[换成自己的内核与时刻](docs/wasm.md)。解压后的程序无需编译器和 Python。

## 从 16 MB 星历读取月地状态

在源码根目录使用 MoonBit `1.0.0-rc3+59b6157b9`、Node.js 和 Python 3.13。以下命令取回校验过的 DE421，构建独立 Wasm，再从真实文件按偏移读取。

```sh
python scripts/fetch_de421.py
moon build bridge --target wasm --release --deny-warn
node scripts/wasm-demo.mjs work/kernels/de421.bsp
```

在 J2000 后 478612800 TDB 秒，月球相对地球的位置约为 `[-269796.3283, 287544.7185, 90589.9602]` km。此例中打开目录及首次求值共交付 3,784 字节，DE421 文件共 16,788,480 字节。计数只涵盖模块请求的字节，不含下载和宿主预读。

| 使用场景 | 入口 |
|---|---|
| 在浏览器或 Node 中加载无导入函数的 Wasm 模块 | [宿主调用示例](docs/wasm.md) |
| 从 MoonBit 按需读取、合并重复范围、限制缓存 | [范围读取](docs/range-reader.md) |
| 对一组天体求共同可用时段，解释中心链缺口 | [计划与批量求值](docs/coverage.md) |
| 在换段时刻保留纳秒余量，读取多项式并求积分 | [双分量时间和解析求值](docs/precision.md) |
| 判断哪些几何变号来自记录跳变，复查月球径向运动 | [月地示例](docs/observations.md)与[JSON 字段](docs/requests.md) |

## 移植范围与独立验证

范围性移植成熟 `jplephem` 的 DAF/SPK type 2/3 读取与切比雪夫核心，库运行只依赖
MoonBit 标准库，支持 Wasm、Wasm-GC、JS、Native。使用 CSPICE 独立生成测试数据，
并用真实 JPL DE430 摘录做文件与跨后端对照。源码、验证和边界见 [使用说明](README.mbt.md)。

与 skycal 等作品在天体位置计算上有交集，与 jplephem 是明确的移植关系。具体范围是
外部 SPK 字节、段优先级及中心链求值；采用条件和固定提交证据见
[功能重合逐项对照](docs/related-work.md)。不以纯 MoonBit 或 Wasm 支持单独主张创新。

```sh
python scripts/fetch_kernel.py
node scripts/query.mjs work/kernels/de430-2015-03-02.bsp testdata/real-example-request.json work/real-state.json
```

这个示例直接读取真实 DE430 摘录，计算地球相对太阳系质心、月球相对地球、火星
质心相对太阳系质心的几何状态。获取脚本只用 Python 标准库，运行求值不需要
CSPICE、NumPy 或 Python；完整独立验证的开发依赖另见使用说明。

无网络时可运行 `moon run cmd/demo --target wasm`，该演示明确使用人工 CSPICE
测试内核；`moon test --target js --deny-warn` 可运行本地回归。

- [十二月申报书](docs/申报书.md)
- [标准、移植范围与来源](docs/provenance.md)
- [同类检索与采用理由](docs/related-work.md)
- [当前验证方法和结果](docs/verification.md)与[早期版本记录](docs/validation.md)

公开身份：`ZYK-ai-nb`。本项目与 MoonGeo 为不同工程，未使用其几何、空间索引实现。
它不提供完整 SPICE、UTC 转 TDB、光行时或参考系旋转，时间和单位必须按说明提供。
