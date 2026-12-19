# 复用同一批采样

在调用方的 `moon.pkg` 中导入 `"haqimi666/tickjoin"`。下面的测试随 `moon test` 一起运行。

```mbt check
///|
test "match a command to its first strictly later sensor reading" {
  let samples = [@tickjoin.tick("ch1", 20), @tickjoin.tick("ch1", 23)]
  let index = @tickjoin.Index::new(samples)
  let query = @tickjoin.tick("ch1", 20)
  let after = @tickjoin.policy(
    direction=Forward,
    allow_exact=false,
    tolerance=3,
  )
  let response = index.lookup(query, policy=after).unwrap()
  assert_eq((response.row, response.time, response.distance), (1, 23L, 3UL))
  assert_eq(index.lookup(@tickjoin.tick("ch2", 20), policy=after), None)
}
```

同一时刻的配置更新按输入顺序生效。保留输入行号可以直接索引原来的字符串列。

```mbt check
///|
test "look up an active configuration" {
  let deployments = [
    @tickjoin.tick("search", 40),
    @tickjoin.tick("api", 20),
    @tickjoin.tick("search", 40),
  ]
  let versions = ["r1", "dev", "r2"]
  let requests = [@tickjoin.tick("search", 45), @tickjoin.tick("search", 39)]
  let rows = @tickjoin.asof(requests, deployments)
  assert_eq(rows.map(r => r.map(x => versions[x.row])), [Some("r2"), None])
}
```

## 在同一份有序日志中处理多个设备

输入表分别按时间排序。查询在两次采样正中间时，最近模式可以选择较晚的读数。

```mbt check
///|
test "interleaved keys, equal distances" {
  let events = [@tickjoin.tick("B", 4), @tickjoin.tick("A", 5)]
  let samples = [
    @tickjoin.tick("A", 3),
    @tickjoin.tick("B", 4),
    @tickjoin.tick("A", 7),
  ]
  let options = @tickjoin.policy(direction=Nearest, tie=Later)
  let rows = @tickjoin.merge_sorted(events, samples, policy=options).unwrap()
  assert_eq(rows.map(x => x.map(h => h.row)), [Some(1), Some(2)])
}
```

## 对一段时间求平均

同一时刻的最后一次记录若标为无效，它所在的整段时间算缺测。此时 `cover` 表示有记录的时长，`integrate` 表示有有效数值的时长。下例里 4 至 7 的无效记录把两个有效区间隔开，0 是有效的读数。

```mbt check
///|
test "zero readings count and unavailable readings make gaps" {
  let samples = [1L, 4L, 7L].map(t => @tickjoin.tick("pump", t))
  let values = [Some(2L), None, Some(0L)]
  let plan = @tickjoin.Index::new(samples).cover("pump", 2, 9).unwrap()
  assert_eq(plan.covered, 7UL)
  let result = plan.integrate(i => values[i])
  assert_eq((result.covered, result.missing), (4UL, 3UL))
  assert_eq(result.mean(), Some(1.0))
}
```

## 复用同一列读数

每个运行区间都可能覆盖许多读数。`meter` 在构建时按时间顺序访问每个具有正时长的采样时刻，同一时刻只访问最后一行。之后可反复查询，结果不受原数值列的变化影响。

```mbt check
///|
test "intersecting measurement windows" {
  let index = @tickjoin.Index::new(
    [100L, 105L, 109L].map(t => @tickjoin.tick("A", t)),
  )
  let watts = [60L, 86L, 70L]
  let meter = index.meter("A", r => Some(watts[r]), hold_for=4)
  let run = meter.integrate(100, 113).unwrap()
  assert_eq((run.covered, run.missing, run.mean()), (12UL, 1UL, Some(72.0)))
  let tail = meter.integrate(107, 111).unwrap()
  assert_eq((tail.covered, tail.missing, tail.mean()), (4UL, 0UL, Some(78.0)))
}
```

### 怎样选择区间算法

只想知道每一段用了哪个原始样本时，用 `cover` 直接得到分段。要给一天中的数百次运行分别汇总时，可把每个有效区间开始前的累积量保存起来。任一时刻的累积量等于该区间之前的总量，加上从区间起点到该时刻的部分。落在缺测时段内时，累积量保持不变。两个端点相减即可得到时长和加权和。对一个键的 n 个采样时刻，准备过程访问 n 次，保留至多 n 条记录，每次查询做两次二分查找。

[基准程序](meter_bench_test.mbt)使用同一个已有的 `Index`。共有 8,192 条同键采样，间隔 3，最长保持时间 2，每 11 条中有 1 条数值缺失。每个窗口长 1,536，相邻窗口起点相差 151。计时前先比较全部窗口的加权和、覆盖时长及缺测时长。表中为一次本机测试，单位为微秒，取三轮各自均值的中位数。

| 工作量 | Wasm GC | JavaScript |
| --- | ---: | ---: |
| 直接分段并汇总 1 个窗口 | 33.07 | 24.53 |
| 建立 Meter 并查询 1 个窗口 | 354.12 | 296.39 |
| 直接分段并汇总 128 个窗口 | 3,880 | 2,920 |
| 建立 Meter 并查询 128 个窗口 | 371.57 | 328.50 |
| 复用已有 Meter 查询 128 个窗口 | 20.15 | 22.21 |

环境为 Windows x64，Moon 0.1.20261207，moonc 1.0.0-rc2，Node.js 24.23.0。两种方法均不含共同的 `Index` 构建和最终浮点均值转换。窗口数量、长度和采样密度改变时，预计算是否划算也会改变。

```sh
moon bench meter_bench_test.mbt --target wasm-gc --release
moon bench meter_bench_test.mbt --target js --release
```
