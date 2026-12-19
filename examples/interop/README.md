# 给 Arrow 事件表附上匹配行

这个工作区直接依赖上两级目录里的 TickJoin，以及 [MoonArrow 0.2.3](https://github.com/buildliming/MoonArrow)。从 Arrow IPC 文件读入两张表，在采样表上建索引，按批处理事件，结果仍为 Arrow 文件。三个输出列都可以为空。

| 新列 | 类型 | 内容 |
| --- | --- | --- |
| `tj_row` | Int32 | 采样表全局行号，从 0 开始，跨批次连续 |
| `tj_time` | 与输入时间列一致 | 所选采样的时间 |
| `tj_gap` | UInt64 | 采样与事件的绝对时间差，单位沿用时间列 |

## 运行

从仓库根目录进入此工作区。MoonBit 测试覆盖 Wasm GC 和 JavaScript，文件命令还需要 Node.js 20 或更新版本。

```sh
cd examples/interop
moon update
moon test . --target wasm-gc
moon test . --target js
moon build bridge --target js --release
node align.mjs --help
```

两份文件均需 `key` 和 `time` 列。键为 Utf8 或 LargeUtf8。时间为 Int64，或双方单位和时区标签相同的 Timestamp。使用 Int64 时，自行保证时钟、纪元和单位一致。空字符串是合法键。键或时间为 `null`、任一输入表的顶层字段名不唯一或事件表已有本次要添加的同名列时，命令会报错。无匹配时，事件行照常保留，只把三个新列置空。

```sh
node align.mjs events.arrow samples.arrow result.arrow --tolerance 3 --status
node align.mjs commands.arrow readings.arrow response.arrow --direction forward --strict
```

默认回看，省略 `--tolerance` 表示不限距离，传入时使用十进制数字 0 至 9，允许前导零，数值最大为 18446744073709551615。`--strict` 排除同刻。最近方向可用 `--direction nearest --later` 把等距选择改为较晚的采样。输出路径必须是新文件。

`--status` 另加一列 `tj_status`。前三类成功匹配，后四类缺测。被拒绝的候选值不会写入那三个可空列。

| 状态 | 原因 |
| --- | --- |
| `earlier`、`same`、`later` | 采样分别早于、等于、晚于事件时间 |
| `unknown_key` | 采样表里没有这个键 |
| `no_candidate` | 有同键采样，但没有所需方向的候选 |
| `exact_excluded` | 排除同刻后，指定方向没有剩余候选 |
| `too_far` | 按方向和同刻规则选出的最近候选超出时差上限 |

使用 [adapter.mbt](adapter.mbt) 的 `annotate` 可以分别指定两张表的键和时间列。这个示例会将文件读入内存，支持的 IPC 类型、编码和大小限制以 MoonArrow 为准。0.2.3 可保留表结构和字段上的 UTF-8 元数据，遇到文件尾或消息级自定义元数据、压缩数据、Float16 或 Decimal 列会报错。大文件分批在线处理可使用核心库的 `Stream` 接口。

## 只传键与时间，保留原表里的分类数据

文件命令会解码两张表的所有列。MoonArrow 0.2.3 支持的字典列限于顶层、Int32 索引、Utf8 或 Binary 值。pandas 的分类列可能使用 Int8 索引或 LargeUtf8 值，即使这个列不参与匹配，也会令整份文件解码失败。错误中的 `events IPC` 和 `samples IPC` 分别指事件文件与采样文件。

使用 PyArrow 时，可以只传 `key` 和 `time`，把结果列附到原事件表。先按上文构建 JS 入口，并按下文安装 PyArrow。在本目录运行以下 Python 代码。

```python
import pyarrow as pa
from projected import align_tables

events = pa.table({"key": ["A", "A"], "time": [101, 99]})
phase = pa.array(["warm", "hot"]).dictionary_encode().cast(
    pa.dictionary(pa.int8(), pa.string())
)
samples = pa.table({"key": ["A", "A"], "time": [100, 102], "phase": phase})
joined = align_tables(events, samples, tolerance=1, status=True)
print(joined["tj_row"].to_pylist())                    # [0, None]
print(samples["phase"].take(joined["tj_row"]).to_pylist())  # ['warm', None]
```

[align_tables](projected.py) 接受两个 `pyarrow.Table`。输入可来自 `pa.Table.from_pandas` 或 `pa.ipc.open_file(...).read_all()`。保留事件表原列、顺序和表结构元数据，`tj_row` 仍按采样表原顺序编号。字符串字典键仅在传递时解码，其他类型的键不会被转成字符串。时间类型和匹配策略沿用文件命令。可选参数为 `direction="backward"`、`tolerance=None`（整数或不限）、`strict=False`、`later=False`、`status=False`。

如果记录用浮点数的位模式保存标记，请用 `align_tables`。它直接保留原事件表的列缓冲区。用 PyArrow 将结果写回 IPC 文件时，`Float32` 和 `Float64` 的标记位也能原样保留。文件命令会先把整表解码再写入，转换可能让信号 NaN 变为静默 NaN。用 Node.js 24.23.0 实测，`Float32` 的 `0x7f800005` 变成了 `0x7fc00005`。

调用时会在临时目录写入两张只含键和时间的表，启动本机 Node.js 运行 MoonBit，并读回带有匹配列的表。两列本身仍需符合 MoonArrow 的类型和规模限制。函数作用于内存中的表，原文件的压缩格式、批次或文件尾属性不在它的处理范围内。

## 用另一种实现写入和复读

在独立 Python 环境中运行下面两条命令。脚本会创建临时表并调用上面构建的程序，不需要准备输入数据。

```sh
python -m pip install --only-binary=:all: pyarrow==23.0.1
python verify.py
```

[verify.py](verify.py) 创建的两条重复读数都发生在基准时刻后第 5 纳秒，分别在第 0 和第 3 行。查到同一时刻时，回看取第 3 行的 86 瓦，严格向前则跳过这两行。五条事件的回看结果按行号还原为 `[60, 155, 86, None, None]`。最后两条分别没有同键采样和超过了最大间隔。脚本还检查已有文件不被覆盖、输入时钟不同、空时间和最大 64 位时间差。

## 对照行号、时间和距离

```sh
python -m pip install pandas==3.0.5
python compare_pandas.py
```

[compare_pandas.py](compare_pandas.py) 固定随机种子，生成 2,048 条事件和 4,096 条乱序采样。pandas 的输入先按时间稳定排序，结果按原始事件行号还原。三种方向、两种同刻规则和三种时差限制共核对 36,864 条结果。每条都比较原行、原时刻和距离。时间轴两端的 440 条结果改用 Python 整数逐行枚举，覆盖等距选晚和最大无符号距离。

## 核对加权均值

在当前目录运行 `python verify_means.py`。这个检查只需要 MoonBit、Node.js 和 Python 标准库。[信号生成器](ratios/main.mbt)在两个后端分别构造 8,192 组两段信号，比较分段积分与预计算索引。Python 依据起止时刻和读数独立计算整数乘积，用 `fractions.Fraction` 得到精确比值，再逐位比较双精度均值。

## 依赖

- [shunge/arrow](https://mooncakes.io/docs/shunge/arrow) 0.2.3（MIT）提供表格和 IPC 读写。
- [PyArrow](https://arrow.apache.org/docs/python/ipc.html) 23.0.1（Apache-2.0）用于 Python 表格接入和跨语言校验。
- [pandas](https://pandas.pydata.org/docs/reference/api/pandas.merge_asof.html) 3.0.5（[BSD-3-Clause](https://github.com/pandas-dev/pandas/blob/main/LICENSE)）只用于离线对照。
- JavaScript 入口负责解析参数和读写文件，匹配在 MoonBit 中完成。
