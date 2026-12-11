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
2. 严格按序把每四个连续字节当作小端 i32 传给 `supply_word(id, blockByteOffset, word)`，返回已接收字节数。传输打包顺序固定，文件内容原样保留，内核可以是大端或小端。调用 `finish_range(id)` 提交完整块。只接受当前请求号与预期偏移，协议错误返回 −9，未完成的请求可继续。
3. 返回 2 表示目录就绪。调用 `begin_state(target, observer, tdb, frame)` 或 `begin_segment(segment, tdb)`。出现 1 时继续按上一步响应。返回 3 时，`component(0..5)` 依次给出位置 XYZ 和速度 XYZ。没有可用结果或分量越界时返回 NaN。
4. `status()` 查看当前状态，`error_detail()` 返回字段偏移或相关编号。错误 −1 到 −8 依次表示格式、未支持、越界、缺段、帧不匹配、中心环、资源限制和无效时间。求值错误后可以继续查询，目录错误后需要重新打开。

用 `python scripts/check_observations.py` 检验真实偏移读取、独立 CSPICE 参考、短读恢复和过期响应拒绝。开发验证使用 Node 的 WebAssembly 引擎，未对所有浏览器运行时逐一实测。
