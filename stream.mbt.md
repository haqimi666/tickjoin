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
