///|
test "unsorted events and an unused suffix of samples are both checked" {
  let bad = [@tickjoin.tick("a", 7), @tickjoin.tick("b", 6)]
  guard @tickjoin.merge_sorted(bad, []) is Err(e) else { fail("events") }
  assert_eq(e.input, @tickjoin.Events)
  assert_eq((e.row, e.previous, e.time), (1, 7L, 6L))
  guard @tickjoin.merge_sorted([@tickjoin.tick("no key", 0)], bad) is Err(s) else {
    fail("unused tail")
  }
  assert_eq(s.input, @tickjoin.Samples)
  assert_eq(s.row, 1)
  assert_eq(@tickjoin.merge_sorted([], []).unwrap(), [])
}

///|
test "sorted scans respect endpoints, duplicate timestamps and strict queries" {
  let lo = @tickjoin.tick("", @int64.MIN_VALUE)
  let hi = @tickjoin.tick("", @int64.MAX_VALUE)
  let events = [lo, lo, @tickjoin.tick("", -1), @tickjoin.tick("", 0), hi]
  for samples in [[], [hi], [lo], [lo, lo, hi, hi]] {
    for policy in options_for_test() {
      assert_eq(
        @tickjoin.merge_sorted(events, samples, policy~).unwrap(),
        @tickjoin.asof(events, samples, policy~),
      )
    }
  }
}

///|
test "sorted batches agree with the row scan across duplicate blocks" {
  let keys = ["a", "b", "c"]
  let events = Array::makei(57, i => {
    @tickjoin.tick(keys[i % 3], (i / 3 - 9).to_int64())
  })
  for seed in 0..<31 {
    let samples = Array::makei(seed * 3, i => {
      @tickjoin.tick(keys[(i * i + seed) % 3], (i / 6 - 7).to_int64())
    })
    for policy in options_for_test() {
      let out = @tickjoin.merge_sorted(events, samples, policy~).unwrap()
      assert_eq(out.length(), events.length())
      for i, h in out {
        assert_eq(
          h.map(v => (v.row, v.time, v.distance)),
          scan(events[i], samples, policy),
        )
      }
    }
  }
}
