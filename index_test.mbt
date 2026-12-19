///|
fn selected(items : Array[@tickjoin.Hit?]) -> Array[Int32?] {
  items.map(h => h.map(v => v.row))
}

///|
test "the most recent reading must have the right device and be fresh" {
  let samples = [
    @tickjoin.tick("A", 105),
    @tickjoin.tick("B", 103),
    @tickjoin.tick("A", 100),
    @tickjoin.tick("A", 105),
  ]
  let tasks = [
    @tickjoin.tick("A", 104),
    @tickjoin.tick("A", 105),
    @tickjoin.tick("A", 110),
    @tickjoin.tick("B", 102),
  ]
  let got = @tickjoin.asof(tasks, samples, policy=@tickjoin.policy(tolerance=4))
  assert_eq(selected(got), [Some(2), Some(3), None, None])
  let h = got[0].unwrap()
  assert_eq((h.time, h.distance), (100L, 4UL))
  assert_eq(@tickjoin.asof([], samples).length(), 0)
  assert_eq(selected(@tickjoin.asof(tasks, [])), [None, None, None, None])
}

///|
test "lookup takes a snapshot and keeps the first and last arrivals" {
  let samples = [
    @tickjoin.tick("x", 6),
    @tickjoin.tick("x", 6),
    @tickjoin.tick("x", 6),
  ]
  let index = @tickjoin.Index::new(samples)
  samples[0] = @tickjoin.tick("other", 0)
  samples.clear()
  let x = @tickjoin.tick("x", 6)
  assert_eq(index.lookup(x).unwrap().row, 2)
  assert_eq(
    index.lookup(x, policy=@tickjoin.policy(direction=Forward)).unwrap().row,
    0,
  )
  assert_eq(
    index
    .lookup(x, policy=@tickjoin.policy(direction=Nearest, tie=Later))
    .unwrap().row,
    2,
  )
  assert_eq(index.lookup(x, policy=@tickjoin.policy(allow_exact=false)), None)
  assert_eq(index.lookup(@tickjoin.tick("other", 6)), None)
}

///|
test "strict search skips every row at the query time" {
  let samples = [5L, 4L, 5L, 4L, 6L, 6L].map(t => @tickjoin.tick("", t))
  let x = @tickjoin.tick("", 5)
  let index = @tickjoin.Index::new(samples)
  let earlier = @tickjoin.policy(direction=Nearest, allow_exact=false)
  let later = @tickjoin.policy(direction=Nearest, allow_exact=false, tie=Later)
  assert_eq(index.lookup(x, policy=earlier).unwrap().row, 3)
  assert_eq(index.lookup(x, policy=later).unwrap().row, 4)
  assert_eq(
    index.lookup(x, policy=@tickjoin.policy(allow_exact=false, tolerance=0)),
    None,
  )
  assert_eq(
    index.lookup(x, policy=@tickjoin.policy(tolerance=0)).unwrap().row,
    2,
  )
}

///|
test "an Int64 time difference can need all 64 unsigned bits" {
  let lo = @tickjoin.tick("t", @int64.MIN_VALUE)
  let hi = @tickjoin.tick("t", @int64.MAX_VALUE)
  let past = @tickjoin.Index::new([lo])
  assert_eq(past.lookup(hi).unwrap().distance, @uint64.MAX_VALUE)
  assert_eq(
    past.lookup(hi, policy=@tickjoin.policy(tolerance=@uint64.MAX_VALUE - 1)),
    None,
  )
  let future = @tickjoin.Index::new([hi])
  assert_eq(
    future.lookup(lo, policy=@tickjoin.policy(direction=Forward)).unwrap().distance,
    @uint64.MAX_VALUE,
  )
  let both = @tickjoin.Index::new([lo, hi])
  let closest = @tickjoin.policy(direction=Nearest)
  assert_eq(both.lookup(@tickjoin.tick("t", 0), policy=closest).unwrap().row, 1)
  assert_eq(
    both.lookup(@tickjoin.tick("t", -1), policy=closest).unwrap().row,
    0,
  )
}

///|
test "nanosecond neighbors beyond the exact integer range of floating point" {
  let epoch = 1700000000000000000L
  let events = [@tickjoin.tick("温度", epoch + 1)]
  let samples = [
    @tickjoin.tick("温度", epoch + 2),
    @tickjoin.tick("温度", epoch),
  ]
  let hit = @tickjoin.asof(events, samples)[0].unwrap()
  assert_eq((hit.row, hit.distance), (1, 1UL))
}
