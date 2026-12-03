# MoonEphem

面向 Wasm 的 SPK 星历读取与求值库：在 MoonBit 中读取外部星历，计算几何位置和速度。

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
- [实际验证记录](docs/validation.md)

公开身份：`ZYK-ai-nb`。本项目与 MoonGeo 为不同工程，未使用其几何、空间索引实现。
它不提供完整 SPICE、UTC 转 TDB、光行时或参考系旋转，时间和单位必须按说明提供。
