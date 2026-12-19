# TickJoin

一次任务在设备 A 上于 104 毫秒开始。A 在 100 和 105 毫秒各采了一次功率，B 在 103 毫秒也采了一次。要还原任务开始时的设备状态，该看哪条读数？

TickJoin 按键和时间为每个事件选出一条采样，返回原始行号、采样时刻和时间差。默认只回看，所以这里选 A 的 100 毫秒。若只接受 3 毫秒内的读数，这次就没有匹配。调用方保留自己的表格和载荷，缺测不会被填成零。

## 运行示例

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
```

[示例数据](examples/power/main.mbt)里第 0 行和第 3 行都是 A 在 105 毫秒的读数。回看时保留后录入的第 3 行。行号从 0 开始。这些合成数据展示采样时刻的匹配，单个读数不能表示整个任务的能耗。

## 匹配约定

输入为同一时钟、同一单位的 `Int64` 时间和字符串键。允许乱序和重复。`asof` 的每个输出槽对应一个输入事件。需要重复检索时可先用 `Index::new` 建立快照，再用 `lookup` 查询。

| 方向 | 选取方法 | 同一时间有多条记录 |
| --- | --- | --- |
| `Backward` | 不晚于事件的最后一次采样 | 取原始顺序最后一行 |
| `Forward` | 不早于事件的第一次采样 | 取原始顺序第一行 |
| `Nearest` | 绝对时间差最小的采样 | 过去和同刻取最后一行，未来取第一行 |

- `tolerance` 为可接受的最大距离，包含端点。省略时不限距离。`allow_exact=false` 跳过与事件同刻的所有采样。
- `Nearest` 遇到两个不同时间等距，默认选早的，可指定 `tie=Later`。若未来数据在决策时不可用，应使用 `Backward`。
- 时间差以 `UInt64` 表示，从最小到最大的 `Int64` 仍可精确表示。索引不保存调用方的数组引用。
- 样本按键分组，每组按时间、行号排序。若共有 m 条采样，建索引最坏需 O(m log m) 次比较。查询在对应组的不同时刻上做二分查找。

## 已按时间排序的日志

如果事件和采样各自按时间递增或持平，可直接调用 `merge_sorted`。不同设备的行可以交错。回看从头扫描，找事件后的第一条采样时从尾部扫描，找最近值时各扫一遍。两边共 n 行、k 个不同键时，平均耗时 O(n)，除输出外使用 O(k) 个位置。输入逆序会返回出错的一侧、行号和相邻两个时刻。

一次合并整份日志可以省掉建索引的成本。若同一批采样只需反复查少量事件，复用 `Index` 更合适。

[用法](guide.mbt.md) · [公共接口](pkg.generated.mbti)

## 验证

```sh
moon check --deny-warn
moon test
moon test --target js
moon bench --release
```

JavaScript 后端需要 Node.js。逐行参考测试枚举 1,296 种四行输入，在 14 个查询和 32 组策略上对比行号、时间和距离。极端时间戳另有独立测试。有序合并使用 31 组重复时间和交错键做 56,544 次对照。基准使用 32 台设备、5 万条事件与 10 万条采样，分别测量建索引并查询、复用索引和带排序检查的合并。

## 参考与许可

[MIT](LICENSE)。对齐方向及同刻筛选参考 [pandas.merge_asof](https://pandas.pydata.org/docs/reference/api/pandas.merge_asof.html) 的公开行为。pandas 采用 [BSD 三条款许可](https://github.com/pandas-dev/pandas/blob/main/LICENSE)。TickJoin 使用 MoonBit 标准库独立实现，输入无需先排序，可自行指定等距偏好。
