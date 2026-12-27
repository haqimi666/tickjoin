# TickJoin

一次任务在设备 A 上于 104 毫秒开始。A 在 100 和 105 毫秒各采了一次功率，B 在 103 毫秒也采了一次。要还原任务开始时的设备状态，该看哪条读数？

TickJoin 按键和时间为每个事件选出一条采样，返回原始行号、采样时刻和时间差。默认只回看，所以这里选 A 的 100 毫秒。若只接受 3 毫秒内的读数，这次就没有匹配。调用方保留自己的表格和载荷，缺测不会被填成零。

## 查询上一次采样

在含有 `moon.mod` 的目录中安装 TickJoin。新建示例时，`moon.mod` 只需一行 `name = "demo/example"`。

```sh
moon add haqimi666/tickjoin@0.1.1
```

下面两个文件放在 `moon.mod` 旁。例子里只保留设备 A 的一条采样。

`moon.pkg`

```text
import {
  "haqimi666/tickjoin",
}

pkgtype(kind: "executable")
```

`main.mbt`

```mbt
fn main {
  let data = @tickjoin.Index::new([@tickjoin.tick("A", 100)])
  let event = @tickjoin.tick("A", 104)
  println(data.lookup(event).unwrap().distance)
}
```

运行 `moon run .`，输出 `4`，即 104 毫秒与 100 毫秒的差值。

## 从源码运行功率示例

安装 [MoonBit](https://www.moonbitlang.com/download/)，然后从源码运行。

```sh
git clone https://github.com/haqimi666/tickjoin.git
cd tickjoin
moon run examples/power
```

```text
A at 104 ms -> row 2, 60 W, age 4 ms
A at 105 ms -> row 3, 86 W, age 0 ms
B at 104 ms -> row 1, 210 W, age 1 ms
A at 114 ms -> no reading within 4 ms
A gap [104, 105) ms
A [100, 113) ms -> 864 W*ms over 12 ms, mean 72 W
```

[示例数据](https://github.com/haqimi666/tickjoin/blob/main/examples/power/main.mbt)里第 0 行和第 3 行都是 A 在 105 毫秒的读数。回看时保留后录入的第 3 行。行号从 0 开始。这些合成数据展示采样时刻的匹配，单个读数不能表示整个任务的能耗。

想直接改变时间限制，可以用[离线工作台](https://github.com/haqimi666/tickjoin/tree/main/lab)。在 `lab` 目录运行 `python build.py`，用浏览器打开 `_build/TickJoin.html`。点选一条事件，在“回看”和“最近”之间切换，时间轴会标出选中行及其时间差。也可以采集本页的定时器和帧回调，查找下一次回调。

## 匹配约定

输入为同一时钟、同一单位的 `Int64` 时间和字符串键。允许乱序和重复。`asof` 的每个输出槽对应一个输入事件。需要重复检索时可先用 `Index::new` 建立快照，再用 `lookup` 查询。

| 方向 | 选取方法 | 同一时间有多条记录 |
| --- | --- | --- |
| `Backward` | 不晚于事件的最后一次采样 | 取原始顺序最后一行 |
| `Forward` | 不早于事件的第一次采样 | 取原始顺序第一行 |
| `Nearest` | 绝对时间差最小的采样 | 过去和同刻取最后一行，未来取第一行 |

- `tolerance` 为可接受的最大距离，包含端点。省略时不限距离。`allow_exact=false` 跳过与事件同刻的所有采样。
- `Nearest` 遇到两个不同时间等距，默认选早的，可指定 `tie=Later`。`Backward` 以记录的事件时间为准。若数据会事后补录，重建决策时已知的信息还需按到达时间筛选。
- 时间差以 `UInt64` 表示，从最小到最大的 `Int64` 仍可精确表示。索引不保存调用方的数组引用。
- 样本按键分组，每组按时间、行号排序。若共有 m 条采样，建索引最坏需 O(m log m) 次比较。查询在对应组的不同时刻上做二分查找。

## 没有匹配时怎样排查

`index.explain` 返回严格早于、正好同刻和严格晚于事件的原始行信息。只有 `result` 为 `Ok` 时才能使用它匹配到的行。缺测可能是找不到键、所需方向没有候选、排除同刻后没有候选，或候选超过时间限制。超过时间限制时还会返回被拒绝的那一行和实际时间差。

对一批事件，`index.profile` 汇总距离分布。`counts` 可以分别数出早于、同刻、晚于的匹配数，以及每种缺测数。`min_tolerance` 给出至少匹配指定条数所需的最小时间差上限。缺少对应设备的采样时，放宽时差也无济于事。[可运行的例子](https://github.com/haqimi666/tickjoin/blob/main/guide.mbt.md)展示了这个区别。

## 一段时间内的有效读数

`index.cover("A", 100, 113, hold_for=4)` 将一段运行时间分成四段。假定每次读数保持到下一次采样，且最长保持 4 毫秒。

| 时间范围（毫秒） | 原始行 | 读数（瓦） | 计入的时长（毫秒） |
| --- | --- | --- | --- |
| [100, 104) | 2 | 60 | 4 |
| [104, 105) | — | 缺测 | 0 |
| [105, 109) | 3 | 86 | 4 |
| [109, 113) | 4 | 70 | 4 |

单点查询允许时间差等于 `tolerance`，所以 104 毫秒能查到 100 毫秒的读数。区间按时长计算，100 毫秒起的 4 毫秒到 104 毫秒就结束了，不能再覆盖 [104, 105)。

`integrate` 按原始行号取整数值，用大整数累计数值与时长的乘积。示例中 (60 × 4 + 86 × 4 + 70 × 4) ÷ 12 = 72 瓦，这是按保持假设估算的有效时段均值。缺测的 1 毫秒不进入分母。回调返回 `None` 时，对应时长也计入缺测。`mean()` 在最后一步把精确比值舍入到最近的双精度浮点数，恰好居中时取尾数为偶数的一侧。需要保留分数时直接使用 `weighted_sum` 和 `covered`。完全缺测时均值为 `None`。

省略 `hold_for` 时，读数持续到下次更新或查询结束。设为 0 时，全段缺测。起止相同时为空，终点早于起点会返回 `InvalidInterval`。查询先二分定位，再逐段输出。

如果要在同一台设备上反复查很多时间段，可通过 `index.meter` 预先计算有效时长和加权和。`meter.integrate(start, stop)` 只查两个端点，返回与 `cover` 后调用 `integrate` 相同的结果。构建需要遍历该键的全部采样时刻，适合重复查询。只查一个短区间或需要每段的原始行时，直接用 `cover`。

## 已按时间排序的日志

如果事件和采样各自按时间递增或持平，可直接调用 `merge_sorted`。不同设备的行可以交错。回看从头扫描，找事件后的第一条采样时从尾部扫描，找最近值时各扫一遍。两边共 n 行、k 个不同键时，平均耗时 O(n)，除输出外使用 O(k) 个位置。输入逆序会返回出错的一侧、行号和相邻两个时刻。

一次合并整份日志可以省掉建索引的成本。若同一批采样只需反复查少量事件，复用 `Index` 更合适。

## 两条日志还在陆续到达

`Stream` 接收乱序事件和采样。两边各自报告一个已收齐的时间。假如事件发生在 20 毫秒，按最近值匹配、最多相差 4 毫秒且等距选晚，即使已有 16 毫秒的候选，仍要等采样端确认 24 毫秒及以前的记录已收齐。此时若补到一条 24 毫秒的采样，结果就会改变。回看模式只需等两边都收到 20 毫秒。

`advance` 每次只返回新确认的事件，按时间、原始事件行排序。超过容量、迟到和进度倒退分别返回错误。积压量可用 `progress()` 查看。传入 `released` 还能得知哪些原始采样可以释放。在消费本批结果之后再删除相应数据。参见[乱序日志示例和内存边界](https://github.com/haqimi666/tickjoin/blob/main/stream.mbt.md)，或运行 `moon run examples/live`。

## 使用本地源码

核心库只依赖 MoonBit 标准库。调试本地改动时，把上面的示例目录放在 `tickjoin` 旁，与它同级。在示例目录的 `moon.mod` 中保留 `"haqimi666/tickjoin@0.1.1"` 依赖，另建一个 `moon.work` 指向源码。

```text
members = [ ".", "../tickjoin" ]
```

在示例目录运行 `moon run .`，输出仍为 `4`。

## 接入表格

已有 Arrow 文件时，[列式表适配器](https://github.com/haqimi666/tickjoin/blob/main/examples/interop/README.md)可直接给事件表加三列，记录采样行号、时间和时差。跨批次的行号可用于回查原采样表的任意列。已有 PyArrow 表时，可以只传键和时间，将匹配结果附回原表，分类和小数等载荷列无需转换。[独立对照脚本](https://github.com/haqimi666/tickjoin/blob/main/examples/interop/compare_pandas.py)可用 pandas 和 Python 整数逐行复核。文件编解码使用 [MoonArrow](https://github.com/buildliming/MoonArrow)（MIT），Python 表格接入和互操作测试使用 [PyArrow](https://arrow.apache.org/docs/python/ipc.html)（Apache-2.0）。

[用法](https://github.com/haqimi666/tickjoin/blob/main/guide.mbt.md) · [公共接口](https://github.com/haqimi666/tickjoin/blob/main/pkg.generated.mbti)

## 验证

在仓库根目录运行。以下命令已用 `moonc 1.0.0-rc3` 验证。

```sh
moon version --all
moon check --deny-warn
moon build
moon test
moon test --target js
moon bench --release
```

JavaScript 后端需要 Node.js。逐行参考测试枚举 1,296 种四行输入，在 14 个查询和 32 组策略上对比行号、时间和距离。区间测试用逐个时刻查找的方式核对 17,920 个时间点，另测整个有符号时间范围的加权和。有序合并使用 31 组重复时间和交错键做 56,544 次对照。对乱序输入逐次检查可确认的事件数量，并将 55,296 条输出与完整采样表逐行核对。基准使用 32 台设备、5 万条事件与 10 万条采样，分别测量建索引并查询、复用索引和带排序检查的合并。

## 参考与许可

[MIT](https://github.com/haqimi666/tickjoin/blob/main/LICENSE)。对齐方向及同刻筛选参考 [pandas.merge_asof](https://pandas.pydata.org/docs/reference/api/pandas.merge_asof.html) 的公开行为。pandas 采用 [BSD 三条款许可](https://github.com/pandas-dev/pandas/blob/main/LICENSE)。TickJoin 使用 MoonBit 标准库独立实现，输入无需先排序，可自行指定等距偏好。
