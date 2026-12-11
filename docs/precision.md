# 两分量 TDB、解析加速度与记录内轨迹

在 J2000 之后 4,294,967,296 秒处，单个 binary64 无法区分相隔一纳秒的两个时刻。若这两个时刻分处记录接缝两侧，先把它们合成一个浮点数会选到同一条记录。MoonEphem 可以分开接收整秒和余量，并让这个余量参与覆盖、优先级、记录选择与切比雪夫求值。

## 下游调用

消费者在 `moon.pkg` 的测试导入段中将 `ZYK-ai-nb/moon-ephem` 别名设为 `@ephem`。示例使用真实接口和一个传入的 type 2 或 3 内核。第二个函数适用于第 0 段在 J2000 前后 5 秒由同一条记录覆盖的情形，仓库中的 `testdata/synthetic-le.bsp` 符合这个条件。

```mbt nocheck
///|
fn sample_motion(
  input : Bytes,
  target : Int,
  observer : Int,
  tdb : Double,
  nanos : Int,
) -> @ephem.Motion raise @ephem.EphemError {
  let kernel = @ephem.Kernel::parse(input)
  let epoch = @ephem.TdbInstant::seconds(tdb, residual=nanos.to_double() * 1.0e-9)
  kernel.motion(target, observer, epoch)
}

///|
fn local_x_mean(input : Bytes) -> Double raise @ephem.EphemError {
  let kernel = @ephem.Kernel::parse(input)
  let a = @ephem.TdbInstant::seconds(-5.0)
  let b = @ephem.TdbInstant::seconds(5.0)
  let location = kernel.locate_record(0, a)
  let record = kernel.read_record(0, location.header.record_index)
  let fit = record.fit(@ephem.X, a, b)
  fit.mean().high
}
```

在人工样本中，`sample_motion(bytes, 10, 0, 0.0, 0)` 的 X 位置为 11.16 km，X 速度为 0.0655 km/s，X 加速度为 −0.0064 km/s²。`local_x_mean` 为约 11.133333333333333 km。这些是用于软件测试的多项式数值。

## 保留时间与结果的低位

- `TdbInstant::seconds(t, residual=dt)` 以 J2000 后的 TDB 秒为单位。`shift` 增加秒数，`since` 在两分量表示内相减，`compare_to` 按时序比较。
- `TdbInstant::julian_date(day, fraction=f)` 接收同一 TDB 时标上的两部分儒略日。转换使用 `((day + f) − 2451545) × 86400`，中间保留加法余量。`julian_parts()` 反向返回最接近的儒略日及有符号低位。它不会从 UTC、TT 或 Unix 时间推算 TDB。时标和零点见 [NAIF Time Required Reading](https://naif.jpl.nasa.gov/pub/naif/toolkit_docs/C/req/time.html)。
- `kernel.motion` 和 `segment_motion` 计算几何位置、速度和加速度，末尾才舍入到 Double。`precise_motion` 和 `precise_segment_motion` 还保留低位，例如 `motion.position.x_parts.high` 和 `.low`。近距离差分宜直接调用 `kernel.motion_change(target, observer, a, b)`，先在两分量表示内相减。它只比较端点，不能证明中间一直有覆盖。
- 末段端点闭合。内部记录接缝由右边记录取得。两分量时刻还参与选择同一目标的最后覆盖描述符。已舍入的外部数据无法恢复低位。错误中的 `OutOfRange` 只携带高位，排查临界时刻时请同时保留原始请求的两部分。

## 从段到多项式

`record_directory(i)` 给出段布局、起始时刻、间隔、记录数和次数。段与记录索引从 0 开始，DAF 字地址从 1 开始。`record_bytes(j)` 返回从 0 开始的字节偏移与长度，不包括段末目录。`boundary(j)` 给出目录网格的第 j 个边界，允许 j 等于记录总数。

`record_header(i,j)` 和 `locate_record(i,t)` 检查 MID、RADIUS 和记录边界，不预读全部系数。`read_record(i,j)` 解码并验证这一条记录，返回可复用对象。读取动作与时间求值分离，直接访问记录仍需在其描述符时间范围内求值。`coefficients` 返回按次数递增的独立副本。指定段的接口允许直接读取被高优先级段遮住的原始内容。

`component_at` 返回单个存储分量的值及一、二阶时间导数。沿用 jplephem 的 Clenshaw 求值思路，额外对递推式求两阶解析导数，每阶都除以记录半径。根据 [NAIF SPK 的 type 2 和 type 3 定义](https://naif.jpl.nasa.gov/pub/naif/toolkit_docs/C/req/spk.html)，两种段的速度来源不同。

| 段类型 | 速度 | 加速度 |
|---|---|---|
| 2 | 对位置拟合求一阶导数 | 对位置拟合求二阶导数 |
| 3 | 直接采用 VX、VY、VZ 的拟合值 | 对编码速度拟合求一阶导数 |

type 2 没有独立存储的 VX、VY、VZ，索取这些系数得到 `None`。type 3 的位置导数与编码速度可以不同。加速度表示所选多项式的分段导数，接缝处按实际选中的记录计算。

## 子区间导出与积分

`record.fit(channel, start, stop, derivative=0)` 把单个分量或其一、二阶时间导数转换到更短的区间。两端须递增且选择同一条记录。转换在切比雪夫基底内完成仿射代换，保留次数，时间复杂度为 O(n²)，临时工作空间为 O(n)。`max_degree` 默认 256。导出的 `coefficients()` 可在独立变量 z 从 −1 到 +1 的区间内使用。`at` 接收实际 TDB 时刻，`mean` 根据各阶基底矩给出时间平均。

`fit.reduce(tolerance)` 从最高阶逐项舍去尾项。`omitted_bound` 利用区间内 `|T_k(z)| ≤ 1`，对舍去的每一高低分量绝对值向上累加，单位与拟合分量相同。`omission_bound(degree)` 可预先核对某个目标次数。这个上界仅限定所表示多项式的截断影响。原始星历拟合、时标误差、区间转换和浮点求值误差均不在其中。连续多次降阶须分别累计预算。

`record.integrate(channel, start, stop)` 解析积分单个存储分量。反转端点会改变符号。`kernel.segment_arc(i, start, stop)` 在单段内逐条记录积分，返回平均位置、平均速度、速度积分、端点位移以及跨过的接缝跳变总和。两端须严格递增，默认最多解码 4096 条记录，包含右端点恰好命中的记录。`record_junction(i, j)` 给出第 j 条记录起点及左右极限，j 从 1 开始。

`smooth_residual = endpoint_displacement − position_jumps − integrated_velocity`。type 2 中同一条记录的速度积分等于位置端点差。type 3 中速度独立存储，因此该量可以非零。单凭差值不宜判定文件质量。积分以切比雪夫基函数差商递推，另用原始时间差缩放，避免在极短区间内直接相减两个几乎相等的归一化端点。总时长落入 binary64 次正规范围，或非零分段宽度归一化后下溢到零时，弧段平均值会拒绝求取。区间运算不做跨段拼接，也不承诺求取实际轨道弧长。

## 独立复验

在源码根目录运行 `python scripts/check_precision.py`。脚本只需 Python 3.10 以上版本和 MoonBit，使用独立构造的 18 段 type 2/3 测试数据，次数覆盖 0、1、2、7、16、31、64、127、256。每段取 8 个时刻，包含大历元的纳秒偏移和两端点。下游消费者使用 Wasm、Wasm GC 与 JS 运行，Python 以 100 位 Decimal 正向递推基函数及其导数，另由基底矩计算整条记录的平均位置。每个后端核对 1,350 个标量并保存 `work/validation/precision.json`。

比较量为绝对差除以 `max(1, |参考值|)`。两分量位置、速度、加速度阈值为 1e−21，Double 平均值阈值为 2e−14。门限只适用于这里的固定样本。系数源精度仍为 binary64，极端指数下的下溢、病态抵消、模型本身与真实天体运动的偏差不由该验证覆盖。该脚本补充已有的 CSPICE 和真实内核验证。
