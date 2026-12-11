# 按需读取 SPK 字节范围

已有完整星历字节时，可直接使用 `Kernel::parse`。当 WebAssembly 组件只能从宿主取得部分字节时，可用 `RangeKernel`，也可以由宿主依次满足 `DirectoryReader` 和查询计划的请求。三种入口共享 DAF 目录校验、记录选择和求值代码。支持现代 DAF/SPK 的两种 IEEE 字节序、类型 2 与 3。时间为 J2000 后 TDB 秒，几何位置为 km，速度为 km/s。默认帧编号 1。帧检查不做坐标变换。

## 同步读取

下游测试项目的 `moon.pkg` 加入以下测试依赖。示例用本库的人工小内核模拟宿主。真实应用只需要根包，并由宿主提供文件大小及按偏移读取的回调。

```moonbit
import {
  "ZYK-ai-nb/moon-ephem" @ephem,
  "ZYK-ai-nb/moon-ephem/testdata" @fixture,
} for "test"
```

将下面两个测试放入 `ranges_test.mbt`，运行 `moon test --target wasm --deny-warn`。

```mbt
test "host reads and cached replay" {
  let data = @fixture.little()
  let kernel = @ephem.RangeKernel::open(
    data.length(),
    fn(start, n) { data[start:start + n].to_owned() },
    policy={ block_bytes: 127, cache_bytes: 4096, max_entries: 8 },
  )
  assert_eq(kernel.stats().record_bytes, 0L)
  let states = kernel.states([
    @ephem.Relative(399, 0, 0.0, 1),
    @ephem.Relative(399, 3, 0.0, 1),
    @ephem.Direct(2, 0.0),
  ])
  assert_eq(states[1], states[2])
  let before = kernel.stats()
  assert_eq(kernel.state(399, 0, 0.0), states[0])
  assert_eq(kernel.stats().reads, before.reads)
  kernel.clear_cache()
  assert_eq(kernel.stats().cached_bytes, 0)
}
```

`open(size, read)` 接受零基字节偏移与字节数。宿主每次必须交回恰好 `n` 个字节。短读、长读、回调异常或重入查询都将失败。读取请求会在 `block_bytes` 的整数倍处拆开，不会为对齐而额外读取相邻字节。目录阶段读取文件头、摘要块、已使用的名称和类型 2/3 的四字尾部。没有读到某条记录时，其系数尚未验证。

缓存按原始记录的起点及长度识别。单次相对查询只取目标与观察者到公共祖先以下的必要记录。换时间后即便命中缓存也重新求值。默认块大小 64 KiB，缓存最多 128 条、原始有效载荷最多 1 MiB，任一缓存限额为零即关闭。超过字节预算的记录仍可单独使用。按最近使用次序淘汰，失败的回调及错误记录不会进入缓存。`clear_cache` 保留累计统计。

## 异步宿主

```mbt
test "directory followed by out of order record replies" {
  let data = @fixture.big()
  let reader = @ephem.DirectoryReader::new(data.length())
  while reader.next_request() is Some(r) {
    reader.supply(r, data[r.offset:r.offset + r.length].to_owned())
  }
  let directory = reader.finish()
  let plan = directory.plan_state(399, 0, 0.0)
  for r in plan.pending().rev() {
    let parts = @ephem.RangeAssembler::new(r.offset, r.length)
    while parts.next_gap(block_bytes=31) is Some(gap) {
      let pos = gap.offset
      ignore(parts.push(pos, data[pos:pos + gap.length].to_owned()))
    }
    plan.supply(r, parts.finish())
  }
  let full = @ephem.Kernel::parse(data)
  assert_eq(plan.finish(), full.state(399, 0, 0.0))
}
```

1. 按 `next_request()` 的顺序取得目录字节。宿主可暂停并在数据到达后调用 `supply`。交错回复或长度错误可重试，目录结构错误会终止本次解析。未完成时调用 `finish()` 会报告缺失位置。
2. 目录就绪后，用 `plan_state` 或 `plan_segment` 获取所需记录。所有请求均属于同一个不可变文件。记录可乱序返回，但相同请求不可重复提交。已完成的记录只保留六个状态分量，最终仍按中心链顺序求和。
3. 若一个回复分多块到达，可用 `RangeAssembler` 按文件绝对偏移写入。一致的重复片段可接受，重叠字节冲突时整个新片段被拒绝。未填满前无法取出结果。默认单次容量上限 1 MiB，可显式调整。每个接收区另用每 32 字节一个 UInt32 的位图追踪缺口。

## 批量查询与资源上限

`RangeDirectory::plan_queries` 接受相对查询和直接段查询。它先核对全部路径和预算，再按物理地址去重，只合并相邻记录，不跨未请求的空隙。用 `cost()` 查看预期字节和求值次数。用 `pending()` 获取窗口，按任意顺序 `supply(window, payload)`。一个窗口的全部记录通过后才接纳该窗口。若最终记录损坏，可重新提交整窗。调用 `finish()` 按原始查询顺序返回状态。同步 `RangeKernel::states` 还会按缓存位置拆分缺失区间。

默认 `RangeBudget` 最多处理 4,096 个查询、65,536 次记录求值、64 MiB 去重后原始记录和 1 MiB 单个传输窗口。不能装入窗口的单条记录会被拒绝。整个文件大小受 `Limits.max_bytes` 约束，默认 256 MiB。长度与偏移均使用 Int32，输入必须包含完整的 8 字节字，最大可表示长度为 2,147,483,640 字节。允许省去未使用的尾部填充。

同步查询在首次取数前查找全部所需记录并记录命中与未命中次数。即使前一个缺页导致后面的缓存项被淘汰，本次查询仍能复用已命中的不可变字节，避免再次请求宿主。批量查询按窗口释放这些引用，出错时也会释放。

缓存字节上限只约束保留的原始记录。进行中的查询可能暂时持有已被淘汰的命中记录，最多为查找时的缓存字节数。总内存还包括目录、计划、状态、正在接收的窗口和宿主自有数据。宿主需固定同一个版本的字节来源，文件变化后重新建立目录与缓存。库不会读取网络、验证服务器标识或强制宿主按需存储。

## 独立验证

安装 `scripts/dev-requirements.txt` 所列的开发依赖后执行以下命令。有本地 DE421 文件时可加 `--kernel 路径`，环境支持 Native 时可加 `--native`。

```sh
python scripts/check_range_consumer.py
```

验证程序在 Python 端持有固定 SHA-256 的 DE421 全文件。它用 CSPICE 选择段、计算几何状态，用 jplephem 读取目录，以精确有理数独立确定记录号。下游 MoonBit 测试仅取得允许的字节区间，越界读取直接报错。样本含首尾历元、记录切换、月地相对运动、火星和太阳等 54 个查询。

本轮对 16,788,480 字节的 DE421，在 Wasm、Wasm-GC、JS 上分别核对了 3,128 字节元数据与 25 条记录的 7,552 字节。127 字节分块下共交付 10,680 字节，缓存完整保留这组记录时重复查询无需再读。数据量只针对该文件及固定样本。另有人工稀疏地址测试把记录放到 1 GiB 偏移处，专门验证高地址访问，未下载或分配 1 GiB 实际内核。
