# 用宿主按需读取真实 SPK

在源码根目录运行以下命令。下载阶段需要 Python 标准库。演示阶段只需要 MoonBit 和 Node.js。

```sh
python scripts/fetch_de421.py
moon build bridge --target wasm --release --deny-warn
node scripts/wasm-demo.mjs work/kernels/de421.bsp
```

`bridge.wasm` 使用 MoonBit 的 Wasm 后端，导入函数表为空。宿主提供总字节数，随后按照模块提出的偏移和长度读取文件。示例的月地相对位置约为 `[-269796.3283, 287544.7185, 90589.9602]` km。这里给的是 J2000 后 478612800 TDB 秒的几何位置。

| 操作 | 累计宿主读取次数 | 累计交付给模块的字节 |
|---|---:|---:|
| 打开 16,788,480 字节的 DE421 目录 | 18 | 3,128 |
| 查询月球相对地球 | 20 | 3,784 |
| 再查询太阳相对地球 | 23 | 4,720 |

统计只包含此示例的读取回调。首次下载数据包、操作系统预读和 Wasm 运行时内存另计。两个查询独立取记录。需要缓存、批次去重或后台乱序加载时，参见 [MoonBit 范围读取](range-reader.md)。

## 直接查询自己的星历

构建后运行 `node scripts/wasm-demo.mjs work/kernels/de421.bsp 301 399 478612800 1`。依次传入内核、目标编号、观察者编号、J2000 后 TDB 秒和可选的帧编号。帧默认为 1。编号只接受带可选负号的十进制整数，时间可用十进制或科学计数法。拒绝非零时间下溢。查询期间须保证文件不变，宿主会复核文件长度与修改时间，无法识别所有等长替换。

运行 `python scripts/build_portable.py` 可生成本地 `work/moon-ephem-wasm.zip`。解压后用 Node 直接运行 `node scripts/wasm-demo.mjs testdata/synthetic-le.bsp 399 0 0` 和 `node scripts/check_protocol.mjs`。此包携带预编译模块、两种字节序的人工数据、适配器及许可，未附真实 JPL 内核。

## 接入已有宿主

[scripts/wasm-kernel.mjs](../scripts/wasm-kernel.mjs) 只使用标准 WebAssembly 和 JavaScript API。把它与构建出的模块放在宿主应用中。下面的函数接收 Wasm 字节和浏览器的 File 对象。模块和文件均由调用方选择。

```js
import { openEphemeris } from './wasm-kernel.mjs';

export async function moonFromEarth(wasmBytes, file, secondsTdb) {
  const reader = await openEphemeris(wasmBytes, file.size, async (offset, length) => {
    const part = file.slice(offset, offset + length);
    return new Uint8Array(await part.arrayBuffer());
  });
  return reader.state(301, 399, secondsTdb);
}
```

JS 适配器按提交顺序串行执行同一实例的查询，拒绝字符串和非有限参数。一次读短后，下一次查询会重新打开目录。每个实例须绑定一份不可变的内核。上游若已经把长小数舍入成合法编号，JS 数值接口无法恢复原字面量。接收不可信 JSON 文件时使用[原文请求接口](requests.md)。

## 无指针协议

1. 调用 `open_kernel(size)`。返回 1 时，用 `request_id()`、`request_offset()`、`request_length()` 取得当前请求。偏移从零开始，长度按字节计。
2. 用 `DataView.getInt32(offset, true)` 将四个字节读为带符号的 32 位整数，严格按序调用 `supply_word(id, blockByteOffset, word)`，返回已接收字节数。文件可为大端或小端。调用 `finish_range(id)` 提交完整块。只接受当前请求号与预期偏移，协议错误返回 −9，拒绝时不消耗字节。
3. 返回 2 表示目录就绪。调用 `begin_state(target, observer, tdb, frame)` 或 `begin_segment(segment, tdb)`。出现 1 时继续按上一步响应。返回 3 时，`component(0..5)` 依次给出位置 XYZ 和速度 XYZ。没有可用结果或分量越界时返回 NaN。
4. `status()` 查看当前状态，`error_detail()` 返回字段偏移或相关编号。错误 −1 到 −8 依次表示格式、未支持、越界、缺段、帧不匹配、中心环、资源限制和无效时间。求值错误后可以继续查询，目录错误后需要重新打开。

直接调用二进制接口的宿主请注意，`supply_word`、`finish_range` 和 `component` 的输入参数在本候选版改为 f64 传递，模块先核验精确整数与范围，再取 Int32。这样可避免语言绑定在进入 Wasm 前把小数编号或高位溢出当作合法响应。JavaScript 适配器的调用形式不变。

运行 `node scripts/check_protocol.mjs` 可复验非法响应、连续短读和损坏目录后的恢复。用 `python scripts/check_observations.py` 检验真实偏移读取和独立 CSPICE 参考。开发验证使用 Node 的 WebAssembly 引擎，未对所有浏览器运行时逐一实测。
