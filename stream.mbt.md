# 持续接收事件和采样

某个服务在 20 毫秒收到请求。第一批配置日志里只有 15 毫秒的版本，更晚送到的第二批还包含 19 毫秒的版本。要查请求使用了哪个配置，先按服务名分组，等配置端声明 20 毫秒及之前的记录已齐，再输出结果。

```mbt check
///|
test "a delayed update precedes the request in event time" {
  let s = @tickjoin.Stream::new(tolerance=10)
  let versions = ["v1", "v2"]
  assert_eq(s.push(Samples, @tickjoin.tick("shop", 15)), Ok(0))
  assert_eq(s.push(Events, @tickjoin.tick("shop", 20)), Ok(0))
  assert_eq(s.advance(Events, 20), Ok([]))
  assert_eq(s.advance(Samples, 18), Ok([]))
  assert_eq(s.push(Samples, @tickjoin.tick("shop", 19)), Ok(1))
  let confirmed = s.advance(Samples, 20).unwrap()
  assert_eq(confirmed.length(), 1)
  let change = confirmed[0].hit.unwrap()
  assert_eq((versions[change.row], change.distance), ("v2", 1UL))
  assert_eq(s.finish(), [])
}
```

## 什么时候可以推进

`advance(Events, t)` 表示以后不会再送入时间小于或等于 t 的事件，`advance(Samples, t)` 对采样作同样的承诺。这一时间也称为水位线。它可以来自已读完的分区或上游明确的进度消息。乱序日志中，当前见过的最大时间一般不足以作此承诺。

| 操作 | 事件端需要收齐到 | 采样端需要收齐到 |
| --- | --- | --- |
| `Backward` | 事件时刻 t | t |
| `Forward` 或 `Nearest` | t | t + 最大时间差，至多为 Int64 最大值 |

这个条件刻意等到整个候选范围收齐，即使有了同刻候选或要求排除同刻也一样。任何一端推进都可能产生输出。收到结果后可以按 `event_row` 放回事件表。没有匹配的事件照样产生一条结果，其中 `hit` 为 `None`。

`finish()` 表示两端结束，按顺序交付剩下的结果并释放缓存。再次调用返回空数组。若只有一端结束，可将这一端的进度推进到 `Int64` 最大值。

## 容量和重试

- 事件与采样分开编号，从 0 开始。只计算成功接收的记录。重复采样仍有自己的行号，即使旧采样已不可能被选中，也会占用输入序号。载荷由调用方按行号保管。
- `max_pending` 限制等待结果的事件条数。`max_stamps` 限制保留的不同（键，时间）组合数。同键同刻的多条采样只需保留最初和最后的行号。两个参数可省略。它们按条目计数，不限制键的字节长度。
- `Capacity` 表示这条记录没有被接收。可先消费另一侧能够安全推进的进度，再重试原记录。不能越过尚未送入的数据推进。若两边相互等待，需在外部缓冲并用更大容量重放，或改用批处理。每侧最多接收 2,147,483,647 条，超出返回 `RowLimit`。
- `Late` 表示数据不晚于本侧已声明的进度，`Regression` 表示进度倒退，`Closed` 表示已经结束。每种错误都不消耗行号，也不撤回已交付的结果。
- 清理时取覆盖待处理事件和未来可接收事件的时间范围。只有当该范围内没有一个时刻能使用这条采样时，才会回收它。例如严格向前查找且最早的事件在 10 时，采样 10 不占用位置，采样 11 可以进入。这个范围包含不同设备的事件和其间的空档，所以仍可能保留最终用不到的记录。水位线停滞或最大时间差很大时，保留量会增加。设置容量后应处理失败返回值。

```mbt check
///|
test "retry a sample after both inputs finish the earlier millisecond" {
  let s = @tickjoin.Stream::new(tolerance=0, max_stamps=1)
  let a = @tickjoin.tick("x", 9)
  let b = @tickjoin.tick("x", 10)
  assert_eq(s.push(Events, a), Ok(0))
  assert_eq(s.push(Samples, a), Ok(0))
  assert_eq(s.push(Samples, b), Err(Capacity(Samples)))
  assert_eq(s.advance(Events, 9), Ok([]))
  let first = s.advance(Samples, 9).unwrap()
  assert_eq(first[0].hit.unwrap().row, 0)
  assert_eq(s.push(Samples, b), Ok(1))
  assert_eq(s.push(Events, b), Ok(1))
  assert_eq(s.finish()[0].hit.unwrap().row, 1)
}
```

## 释放原始采样

`Stream` 保存行号。图像、读数或配置对象仍由调用方保存。若把这些值一直追加到数组，内部清理了时间戳，外部数组仍会随运行时间增长。

可以准备一个 `Array[Int32]`，在每次 `push(Samples, ...)`、两侧的 `advance` 及 `finish` 中传入 `released`。方法会追加从此以后不再使用的采样行号。它不持有该数组，也不重发之前省略的通知。

1. 接收一条采样成功后，先用返回行号保存它的值。这次接收的行号也可能立刻出现在释放列表里。
2. 先消费本次返回的全部事件。它们仍可能用到本次释放的行，甚至多个事件会用到同一行。
3. 再按列表删除载荷，清空列表。失败的操作不会增加通知。
4. 事件载荷可在对应的 `event_row` 输出后单独释放。`released` 只包含采样行号。

```mbt check
///|
test "keep the value until the last result has been read" {
  let s = @tickjoin.Stream::new(tolerance=0)
  let payload : Map[Int32, String] = Map([])
  let released = []
  let at = @tickjoin.tick("door", 5)
  let id = s.push(Samples, at, released~).unwrap()
  payload[id] = "open"
  ignore(s.push(Events, at).unwrap())
  assert_eq(s.advance(Events, 5, released~), Ok([]))
  let events = s.advance(Samples, 5, released~).unwrap()
  assert_eq(released, [id])
  assert_eq(payload[events[0].hit.unwrap().row], "open")
  for row in released {
    payload.remove(row)
  }
  released.clear()
  assert_eq(payload.length(), s.progress().retained_rows)
  assert_eq(payload.length(), 0)
}
```

同键同刻的多条采样中，回看只留下最后一行，向前只留下第一行。最近模式可能同时用到第一行和最后一行，所以每个时刻最多占两个行号。`retained_rows` 统计仍在使用的行号数。即使进度不动，持续收到同刻更新也无需保留中间版本。

完整的[双通道示例](examples/live/main.mbt)每次送入 4 个乱序事件和 4 条采样。第一组的时刻 2 有三条采样，依次为第 0、2、3 行。时刻 1 在两次测量之间，等距选晚时取时刻 2 的首行。时刻 2 本身取最后一行。另一通道没有采样。

```sh
moon run examples/live
```

```text
event 1 at 0 -> packet 1
event 2 at 1 -> packet 0
event 3 at 1 -> no reading
event 0 at 2 -> packet 3
16384 events, 4096 missing, 16384 packets released
peak after draining: 5 packets, final: 0
```

这里的峰值在处理完每次通知后读取，只统计表中保留的采样条目。它随输入分布和水位线推进方式变化，不包括正在处理的一批数据或对象本身的字节大小。
