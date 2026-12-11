# 用同一份 SPK 解释月地几何状态

这个例子从 J2000 TDB 的 0 秒开始，连续取 31 天，含两端共 32 个日采样。需要 MoonBit、Node.js 和 Python 3。Python 只用于获取数据。没有网络时，可使用最后一节的人工内核运行测试。

```sh
python scripts/fetch_de421.py
node scripts/query.mjs work/kernels/de421.bsp testdata/lunar-month.json work/month.json
```

[完整请求](../testdata/lunar-month.json)由九个操作组成。结果数组从 0 开始编号。先看 `results[2]`。月球 301 和地球 399 在这个文件中都相对于地月质心 3。两条腿分别求值得到的向量相减，得到所求相对状态。继续沿两者共同的上游计算会引入两份相同的大量，库在共同中心处停止。

| 结果下标 | 内容 | 可复查的量 |
|---|---|---|
| 0、1 | 目录与 DAF 注释 | 15 个目标、15 行注释。目录给的是描述符并集，有覆盖仍可能遇到帧或中心问题。 |
| 2 | 两条中心链与最后的相减 | 每条边有段号、记录号、字节范围、归一化参数和对应状态。 |
| 3 | 解析加速度 | TDB 余量为一纳秒。对类型 3 求编码速度的导数。 |
| 4、5 | 月地视线与日月夹角 | 距离为 km，角度为弧度，速率按秒。无方向的零距离返回错误。极点经度和经纬速率为空。 |
| 6、7 | 计划与逐日状态 | 检查每个区间的开闭边界，日采样成功 32 次。 |
| 8 | 几何径向速度变号 | 8 个多项式区间内得到 3 个变号区间，每个宽度小于等于 0.001 秒。 |

## 读懂变号区间

令相对位置为 r，相对速度为 v。径向速度是单位视线向量与 v 的内积。上例用 21,600 秒步长找符号相反的相邻采样，再二分到指定的时间宽度。独立验证脚本用 CSPICE 按一小时步长另行搜索。三个参考时刻依次约为 J2000 后 260603.7275、1594118.2507 和 2640030.7185 TDB 秒。它们分别落在先降、再升、再降的变号区间。脚本还与 CSPICE 比较日采样、角距和 DAF 注释。

- `brackets` 记录两端时刻和函数残差。浮点值恰为零时 `sampled_zero` 只证明该次采样得到零。二分遇到相邻可表示时刻会提前停止，可直接检查两端宽度。
- `boundary_changes` 单列段优先级变化或多项式换段时两边异号的情况。区间之间有数据缺口时在 `gaps` 列出，不跨缺口求根。
- 采样不能保证发现切触或一步内的多次变号。零距离时径向速度无定义，恰好采到会报错，跨越奇点的异号也不能证明存在零点。类型 3 的位置和速度可独立拟合，速度变号不一定对应位置函数的极值。需要物理解释时须复核两端的距离、连续性和内核来源。
- 经度与位置角取值范围为 [0, 2π)，位置角从第一个目标处的北向朝东向计量。两方向平行或反平行时，位置角与夹角变化率均无唯一值。视线和夹角使用同历元的几何向量，未处理光行时、大气折射和参考系旋转。

## 在 MoonBit 下游使用

在测试导入中将根包别名设为 `@ephem`，将 `ZYK-ai-nb/moon-ephem/testdata` 别名设为 `@fixture`。以下人工样本故意让高优先级段带来两次位置跳变。若把跳变当成连续曲线，就会错误报告两次穿越。

```mbt
///|
test "two changes of source do not produce a continuous crossing" {
  let kernel = @ephem.Kernel::parse(@fixture.little())
  let plan = kernel.plan(499, 0, -20.0, 20.0)
  let normal : @ephem.Vec3 = { x: 1.0, y: 0.0, z: 0.0 }
  let result = plan.search(
    @ephem.PlaneLevel(normal, 250.0),
    @ephem.SearchOptions::new(2.0, 0.01),
  )
  assert_eq(result.brackets.length(), 0)
  assert_eq(result.boundary_changes.length(), 2)
  let trace = kernel.decompose(499, 0, -10.0)
  assert_eq(trace.target_leg[0].location.header.directory.segment_index, 4)
}
```

`Kernel::visit_records` 可逐条遍历一段内的记录。它按双分量时间裁剪首尾，内部接缝由右侧记录拥有。如果查询恰好在接缝结束，会保留最后的单点。读取系数时可用访问器拿到的记录号调用 `read_record`，无需为其余记录分配系数数组。
