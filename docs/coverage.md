# 从星历区间到观测时间表

给定一批 TDB 时刻，先确定目标与观察者能否沿中心链相遇，再求取共同参考系下的几何状态。相同内核和时间范围可以复用同一份计划。计划保留原内核，所有段编号均从 0 开始。时间是 J2000 之后的 TDB 秒，位置单位为 km，速度单位为 km/s。这里的覆盖仅指星历数据可用性，不表示目标实际可见。

## 可运行的下游用例

在依赖 MoonEphem 的消费者工程中，在 `moon.pkg` 加入以下测试导入。

```moonbit
import {
  "ZYK-ai-nb/moon-ephem" @ephem,
  "ZYK-ai-nb/moon-ephem/testdata" @fixture,
} for "test"
```

把下一段保存为 `coverage_test.mbt`，运行 `moon test --target wasm`。示例使用本工程的人工 CSPICE 内核。接入实际内核时，将 `@fixture.little()` 换为调用者提供的不可变字节，并按所用文件的目标编号和时间范围重新设置查询。

```mbt
///|
test "plan an exposure around a change of segment priority" {
  let kernel = @ephem.Kernel::parse(@fixture.little())
  let plan = kernel.plan(499, 0, -40.0, 40.0)
  let exposure = @ephem.TimeSpan::new(-10.0, 10.0)
  assert_true(plan.coverage().covers(exposure))
  assert_eq(plan.usage(4).spans(), [exposure])
  assert_eq(plan.gaps().length(), 2)
  let rows = plan.sample_grid(-40.0, 10.0, 9)
  assert_true(rows[0].result is Err(@ephem.NoSegment(499)))
  assert_true(rows[4].result is Ok(_))
  assert_eq(plan.state(10.0), kernel.segment_state(4, 10.0))
  let group = kernel.plan_group([
    { target: 399, observer: 0, frame: 1 },
    { target: 3, observer: 0, frame: 1 },
  ], -40.0, 40.0)
  assert_true(group.at_least(2).covers(exposure))
  let row = group.sample_at(0.0)
  assert_eq(row.evaluated_segments, 2)
  assert_true(row.results[0] is Ok(_) && row.results[1] is Ok(_))
}
```

目标 499 在 `[-30,30]` 有一段数据，后写入的第 4 号段在 `[-10,10]` 优先。其余部分由第 3 号段覆盖，区间为 `[-30,-10)` 和 `(10,30]`。求两列状态时，399→3→0 和 3→0 共用 3→0，故在同一时刻只需要读取并计算两条不同的边。

## 区分三层覆盖

| 入口 | 回答的问题 | 仍需检查的条件 |
|---|---|---|
| `kernel.target_coverage(body)` | 哪些摘要区间提到这个目标 | 中心、参考系、类型、系数 |
| `kernel.effective_segments(body, start, end)`、`segment_visibility(index)` | 哪一段会胜出，原段的哪些时刻被谁遮盖 | 胜出段可能不支持求值 |
| `kernel.plan(target, observer, start, end, frame=1)` | 双方是否能连接到共同中心，所需段的类型和帧是否匹配 | 实际求值仍需验证记录中点、半径、系数、溢出 |

单个时刻可调用 `locate(t)` 获取区间与路径。可用区间含 `route`，列出共同中心、目标和观察者两侧所需的段下标。缺口含 `gap`，具体原因有两端无法连通、循环、超出中心链深度、帧不符或不支持的类型。后两种给出胜出段编号和实际帧或类型。未支持的高优先级段仍会遮盖旧段。计划只检查共同中心以下的必要路径。若同一路径的前一段系数损坏、后一段帧不符，定位结果报告可预知的帧问题，实际求值仍按遍历顺序先报告记录损坏。相同目标与观察者的相对状态恒为零，但时刻仍须有限并落在计划内。

`plan.coverage()` 和 `plan.gaps()` 将相邻同类窗口合并，`plan.spans()` 额外保留路径切换。用 `usage(index)` 可以查询真正需要某段的时刻。用 `required_segments(windows)` 可列出选定窗口内用到的不同段，按首次使用顺序排列。返回的数组可由调用者修改，不影响计划。

## 时间集合与排期

`TimeSpan::new(a, b)` 默认闭区间，可用 `start_closed=false` 或 `end_closed=false` 打开对应一端。相同界点只允许闭单点。倒置、空区间、NaN 和无穷值会报错。空集合用 `TimeWindows::from_spans([])` 表达。区间按实数语义处理，所以相邻两个 Double 之间的开区间可能没有可表示的采样时刻。

- `union`、`intersection` 和 `difference` 可用来合并多次观测、与设备开放时段求交、扣除维护时段。`clip` 和 `complement` 在指定范围内裁剪或求补集。
- `contains(t)` 只检验一个时刻。`covers(exposure)` 检查曝光全过程，哪怕中间仅缺一个点也返回 false。
- `with_margins(before, after)` 以秒为单位向内收缩各连通区间，得到前后采样均能落在同一连续窗口中的候选时刻。若非零偏移在 Double 加减后完全消失，会拒绝请求。边界算术按 Double 舍入。
- `plan_group` 使用同一内核和时间范围构建多列计划。对 `at_least(k)` 指定列数可计算至少 k 列同时有路径的窗口。重复列单独计数。同一行共用的段只求值一次，下一行会重新求值。某条记录损坏只影响依赖它的列。

## 批量求值与限制

`states(times)` 和 `grid(first, step, count)` 在首个失败时抛错。`sample(times)` 和 `sample_grid(first, step, count)` 按输入顺序逐项返回 `Result`，保留重复时刻。网格时间按 `first + i * step` 独立计算，支持负步长。步长为零、相邻时刻因舍入而重合、生成非有限时刻都会拒绝整张网格。超出计划范围的单项返回 `OutOfRange`，计划内的断链返回 `NoSegment`。如需只保留部分结果，使用 `visit_grid` 回调，返回 false 即停止。回调前验证全部网格时刻，运行中超出资源预算时可能已有部分回调生效。

`PlanLimits::default()` 限制 16,384 个文件摘要、32,768 个保留区间、1,000,000 次边访问和 100,000 个样本。阈值可调，上限分别是 1,000,000、1,000,000、10,000,000 和 1,000,000。联合计划最多 256 列，区间数和访问数按全组累计，样本数按行数乘列数计算。联合规划的区间与列组合数另受相同的边访问上限约束。建计划和每次批量求值分别计费。预算超限抛出 `LimitExceeded`，禁止把截断结果当成完整观测序列。

扫描按所有相关段的起止时刻排序，每个目标用段索引最大堆选择胜出者。相同时间先加入开始段，解析端点，再移除终止段，最后处理到下一端点的开区间。无需以浮点中点猜测区间状态。文件含 N 段时，事件排序及堆操作总计 O(N log N)，另需沿实际中心链访问的工作量。已规划的单时刻定位为区间数的对数复杂度，后续实际求值仍与所用多项式阶数和路径长度有关。

复验可运行 `moon test --target wasm --deny-warn`。测试覆盖双字节序 CSPICE 相对状态、端点切换、单点遮盖、中心变化、坏记录隔离和独立逐段扫描。上述时间集合、扫描和联合排期逻辑由本项目实现，沿用已有求值器与 [jplephem 许可说明](../LICENSE-jplephem)。
