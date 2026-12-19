///|
test "bench overlapping windows of the same signal" (b : @bench.T) {
  let source = Array::makei(8192, i => {
    @tickjoin.tick("pump", (i * 3).to_int64())
  })
  let index = @tickjoin.Index::new(source)
  let values = Array::makei(8192, i => {
    if i % 11 == 0 {
      None
    } else {
      Some((i % 113 - 40).to_int64())
    }
  })
  let read = fn(row) { values[row] }
  let starts = Array::makei(128, i => (i * 151 + 1).to_int64())
  let prepare = fn() { index.meter("pump", read, hold_for=2) }
  let scan = fn(start : Int64) {
    index
    .cover("pump", start, start + 1536, hold_for=2)
    .unwrap()
    .integrate(read)
  }
  let query = fn(m : @tickjoin.Meter, start : Int64) {
    m.integrate(start, start + 1536).unwrap()
  }
  let m = prepare()
  let query_all = fn(m) { starts.map(t => query(m, t)) }
  guard starts.map(scan) == query_all(m) else {
    abort("window sums or coverage differ")
  }
  b.bench(name="segment one window", fn() { b.keep(scan(starts[0])) })
  b.bench(name="build meter and query once", fn() {
    b.keep(query(prepare(), starts[0]))
  })
  b.bench(name="segment 128 windows", fn() { b.keep(starts.map(scan)) })
  b.bench(name="build meter and query 128", fn() {
    b.keep(query_all(prepare()))
  })
  b.bench(name="reuse meter for 128", fn() { b.keep(query_all(m)) })
}
