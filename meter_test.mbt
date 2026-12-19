///|
test "prepare one snapshot and reuse it across gaps, replacements and edits" {
  let samples = [7L, 4L, 1L, 7L, @int64.MAX_VALUE].map(t => {
    @tickjoin.tick("v", t)
  })
  let values = [Some(-9L), None, Some(8L), Some(2L), Some(3L)]
  let seen = []
  let index = @tickjoin.Index::new(samples)
  let m = index.meter(
    "v",
    fn(row) {
      seen.push(row)
      values[row]
    },
    hold_for=2,
  )
  assert_eq(seen, [2, 1, 3])
  values.clear()
  let total = m.integrate(0, 10).unwrap()
  assert_eq((total.covered, total.missing, total.weighted_sum), (4UL, 6UL, 20N))
  assert_eq(total.mean(), Some(5.0))
  let overlap = m.integrate(2, 8).unwrap()
  assert_eq(
    (overlap.covered, overlap.missing, overlap.weighted_sum),
    (2UL, 4UL, 10N),
  )
  assert_eq(m.integrate(4, 7).unwrap().mean(), None)
  assert_eq(m.integrate(4, 4).unwrap().missing, 0UL)
  assert_true(m.integrate(8, 7) is Err(_))
  for
    empty in [
      index.meter("unknown", _ => Some(1)),
      index.meter("v", _ => Some(1), hold_for=0),
    ] {
    let all = empty.integrate(@int64.MIN_VALUE, @int64.MAX_VALUE).unwrap()
    assert_eq(
      (all.covered, all.missing, all.mean()),
      (0UL, @uint64.MAX_VALUE, None),
    )
  }
}

///|
test "weighted means round the exact ratio once, including half-way cases" {
  let ticks = 9007199254740992L
  let single = @tickjoin.Index::new([@tickjoin.tick("", 0)])
  let constant = single.cover("", 0, ticks + 1).unwrap().integrate(_ => Some(3))
  assert_eq(constant.weighted_sum, 27021597764222979N)
  assert_eq(constant.mean(), Some(3.0))
  let value = fn(x : Int64, y : Int64, last : Int64) {
    let index = @tickjoin.Index::new([
      @tickjoin.tick("", 0),
      @tickjoin.tick("", ticks - last),
    ])
    index
    .meter("", i => Some(if i == 0 { x } else { y }))
    .integrate(0, ticks)
    .unwrap()
    .mean()
    .unwrap()
  }
  assert_eq(value(1, 2, 1), 1.0)
  assert_eq(value(1, 2, 3), 1.0000000000000004)
  assert_eq(value(-1, -2, 3), -1.0000000000000004)
  assert_eq(value(2, 1, 1), 2.0)
  assert_eq(value(5, -5, ticks / 2).reinterpret_as_uint64(), 0UL)
  assert_eq(value(@int64.MAX_VALUE, @int64.MAX_VALUE, 5), 9223372036854775808.0)
  let smallest = @tickjoin.Index::new([
    @tickjoin.tick("a", @int64.MIN_VALUE),
    @tickjoin.tick("a", @int64.MIN_VALUE + 1),
  ]).meter("a", i => Some(if i == 0 { 1L } else { 0L }))
  let tiny = smallest.integrate(@int64.MIN_VALUE, @int64.MAX_VALUE).unwrap()
  assert_eq(tiny.weighted_sum, 1N)
  assert_eq(tiny.mean().unwrap().reinterpret_as_uint64(), 0x3bf0000000000000UL)
}

///|
test "integral prefix subtraction matches both a tick scan and explicit segments" {
  let mut checked = 0
  let rng : Draw = { state: 412U, }
  for _ in 0..<32 {
    let samples = Array::makei(24, _ => rng.item(rng.below(11) - 8))
    let values = Array::makei(24, _ => {
      let v = rng.below(17) - 8
      if v % 4 == 0 {
        None
      } else {
        Some(v.to_int64())
      }
    })
    let index = @tickjoin.Index::new(samples)
    for hold in [None, Some(0UL), Some(1UL), Some(2UL), Some(4UL)] {
      for key in ["k", "", "通道"] {
        let prepared = index.meter(key, i => values[i], hold_for?=hold)
        for _ in 0..<32 {
          let t = rng.below(22) - 11
          let stop = t + rng.below(17)
          let mut known = 0UL
          let mut sum = 0L
          for instant in t..<stop {
            let q = @tickjoin.tick(key, instant.to_int64())
            guard scan(q, samples, @tickjoin.policy()) is Some((row, _, age)) else {
              continue
            }
            if hold is Some(limit) && age >= limit {
              continue
            }
            if values[row] is Some(number) {
              known += 1
              sum += number
            }
          }
          let start = t.to_int64()
          let end = stop.to_int64()
          let expected = index
            .cover(key, start, end, hold_for?=hold)
            .unwrap()
            .integrate(i => values[i])
          let actual = prepared.integrate(start, end).unwrap()
          assert_eq(actual, expected)
          assert_eq(actual.weighted_sum, @bigint.BigInt::from_int64(sum))
          assert_eq(actual.covered, known)
          assert_eq(
            actual.missing,
            (end - start).reinterpret_as_uint64() - known,
          )
          checked += 1
        }
      }
    }
  }
  assert_eq(checked, 15360)
}
