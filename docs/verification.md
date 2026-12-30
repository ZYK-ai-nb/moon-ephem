# 0.2.3 验证记录

[申报书](申报书.md)保留初审时的进度。0.1.0 读取完整字节并求相对状态。0.2.0 增加按需读取、可单独加载的 Wasm 模块、时段规划、双分量时间与月地运动示例。0.2.1 修正了实数零的输入校验，范围仍为 DAF/SPK type 2、3。移植来源与数据取得方式见[来源说明](provenance.md)。

## 先做离线复验

在源码根目录使用 MoonBit `1.0.0-rc3+59b6157b9`、Node.js 24 和 Python 3.13。随库提供两种字节序的人工内核。以下步骤不需要下载真实星历。

```sh
moon version --all
moon check --target all --deny-warn
moon fmt --check
moon info
moon test --target wasm --deny-warn
moon test --target wasm-gc --deny-warn
moon test --target js --deny-warn
moon run cmd/demo --target wasm
python scripts/check_readme.py
python scripts/check_cli.py
python scripts/check_request.py
python scripts/check_precision.py
python scripts/build_portable.py
```

0.2.3 没有修改求值代码或原有的 91 项测试。以同一提交的[公开 CI](https://github.com/ZYK-ai-nb/moon-ephem/actions/workflows/ci.yml) 为准：RC3 在 Debug 和 Release 下分别运行 `moon check`、`moon build` 和 `moon test`，均启用 `--deny-warn`。支持的后端为 Wasm、Wasm-GC、JS 和 Native。Windows 的 Native 构建建议使用 MSVC。

**时间与编号的边界**　`python scripts/check_request.py` 将相同的十进制原文分别放入编号、时间和时间余量字段。以 `0.` 开头，后接 4094 个零时，长度刚好等于编号上限，观察者 0 有效。再补一位零，编号应报 `Malformed`，时间与余量仍按零求值。末尾再添非零位，时间必须报 `InvalidTime`，余量报 `Malformed`。同时测量返回的位置和速度，防止错误的时间被静默接受。

**中心环与缓存回归**　人工内核中 901 和 902 互为中心。交换查询方向时，两次查询都应拒绝歧义环。如果目标和观察者先在共同节点汇合，汇合点上游的环不影响必要的相对状态。测试覆盖标量、精密时间、覆盖计划、分解和按需读取。另在只容一条记录的缓存中预热后续记录，禁止宿主第二次提供该记录，检查前面发生一次缺页后仍能完成批次或中心链。

**独立模块**　在解压后的离线包中运行 `node scripts/check_protocol.mjs`。按两种字节序逐块重放，拒绝小数编号、越界偏移、无效打包字和迟到回执。再依次触发短读、损坏的目录、宿主离线，恢复字节源后同一实例须返回原先的正确状态。

**编号回归**　将下列内容保存为 `input.json`，运行 `node scripts/query.mjs testdata/synthetic-le.bsp input.json output.json`。检查 `results` 中的每项。

```json
{"queries":[{"target":399.0000000000000001,"observer":0,"tdb":0},{"target":399,"observer":0,"segment":0,"tdb":0},{"target":39900e-2,"observer":0,"tdb":0}]}
```

前两项应返回 `Malformed`。第一项按十进制原文看有非零小数，第二项混用了两种寻址方式。第三项精确等于整数 399，应返回有效状态，位置第一分量约为 122.32 km。更多输入限制见[请求说明](requests.md)。

## 用外部参考实现核对

```sh
python -m pip install -r scripts/dev-requirements.txt
python scripts/generate_fixtures.py --check
python scripts/check_real_kernel.py
python scripts/check_range_consumer.py
python scripts/check_observations.py
moon build bridge --target wasm --release --deny-warn
node scripts/wasm-demo.mjs work/kernels/de421.bsp
```

下载脚本核对固定哈希。缺少真实数据时会尝试下载，失败则终止。可预先缓存两个文件到 `work/kernels`。CSPICE、jplephem 和 NumPy 仅用于开发验证。几何状态使用 J2000 参考系、J2000 起算的 TDB 秒、km 和 km/s，无光行时修正。

| 对象 | 独立参照与检查结果 |
|---|---|
| 人工内核 | 每种字节序 39 段、204 组状态。覆盖重叠段、最后端点和异常中心链。 |
| DE430 摘录 | 994 组状态。对照 CSPICE 的最大位置分量差为 0 km，最大速度分量差约为 1.42 × 10⁻¹⁴ km/s。仅 CSPICE 的输入副本补齐未使用的物理记录尾部。 |
| DE421 | 文件接口和无导入的 Wasm 模块分别核对 1,275 组状态。文件接口在样本中最大位置分量差为 0 km，最大速度分量差约为 3.55 × 10⁻¹⁵ km/s。另有 15 个越界时刻被拒绝。 |
| 范围读取 | 独立消费者对照 54 组状态。读取 3,128 字节目录和 7,552 字节记录，缓存重放未新增读取。每个后端均检查。 |
| 高阶与短间隔 | 用 100 位十进制正向递推核对 18 段、最高 256 阶的人工数据，每个后端 1,350 项标量检查。 |
| 月地示例 | 32 个逐日样本，8 个多项式区间。独立参考找到的 3 个径向速度变号时刻都落入返回区间，每个区间宽度不超过 0.001 秒。 |

真实状态按分量使用绝对和相对容差之和，位置为 `1e-6 + 2e-15 * abs(reference)`，速度为 `2e-12 + 2e-14 * abs(reference)`。有限样本的零差值不表示所有星历均无误差。读量只计算宿主交给模块的字节。[变号搜索](observations.md)受采样间距限制，不保证捕获相切或同一采样间隔内的多次过零。

## 分发检查

发布后运行 `python scripts/check_readme.py --registry`。脚本新建临时工程，不生成 `moon.work`，从 `moon tree --json` 核对注册表来源和确切版本，再进入该工程执行 `moon test guides_test.mbt`，每个后端必须通过 5 个示例。0.2.2 在临时工程的父目录执行测试，可能错误地运行主仓库的 91 项测试；该结果不能作为独立安装通过的依据。配有 C 工具链时可加 `--native`。在发布提交上手动触发 CI 会复验四个后端的独立安装。

在 Git 检出目录运行 `python scripts/check_package.py`。脚本本地执行 `moon package --frozen`，核对包内文件清单、字节及两个许可文件，解压后重跑文档消费者、命令行和请求测试，再用大端内核验证独立 Wasm。该命令不会上传模块。各检查生成的摘要位于 `work/validation`。
