///|
fn log_rows(length : Int32, step : Int32) -> Array[@tickjoin.Tick] {
  let names = Array::makei(32, i => "device-" + i.to_string())
  Array::makei(length, i => @tickjoin.tick(names[i % 32], (i * step).to_int64()))
}

///|
test "bench one-off joins and repeated queries over sorted device logs" (
  b : @bench.T,
) {
  let events = log_rows(50000, 2)
  let samples = log_rows(100000, 1)
  let index = @tickjoin.Index::new(samples)
  let policy = @tickjoin.policy(tolerance=40)
  let expected = events.map(e => index.lookup(e, policy~))
  guard expected == @tickjoin.merge_sorted(events, samples, policy~).unwrap() else {
    abort("merge disagrees with the index on the benchmark data")
  }
  b.bench(name="build index and query", fn() {
    b.keep(@tickjoin.asof(events, samples, policy~))
  })
  b.bench(name="query existing index", fn() {
    b.keep(events.map(e => index.lookup(e, policy~)))
  })
  b.bench(name="validate order and merge", fn() {
    b.keep(@tickjoin.merge_sorted(events, samples, policy~).unwrap())
  })
}
