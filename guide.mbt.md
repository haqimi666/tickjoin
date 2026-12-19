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
