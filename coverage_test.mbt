///|
test "duplicate updates cut the interval and the gap stays visible" {
  let samples = [
    @tickjoin.tick("A", 105),
    @tickjoin.tick("B", 103),
    @tickjoin.tick("A", 100),
    @tickjoin.tick("A", 105),
    @tickjoin.tick("A", 109),
  ]
  let index = @tickjoin.Index::new(samples)
  let plan = index.cover("A", 100, 113, hold_for=4).unwrap()
  let parts = plan.segments()
  assert_eq(parts.map(p => (p.start, p.stop, p.sample.map(h => h.row))), [
    (100L, 104L, Some(2)),
    (104L, 105L, None),
    (105L, 109L, Some(3)),
    (109L, 113L, Some(4)),
  ])
  parts.clear()
  assert_eq(plan.segments().length(), 4)
  assert_eq((plan.covered, plan.missing), (12UL, 1UL))
  let watts = [80L, 210L, 60L, 86L, 70L]
  let power = plan.integrate(i => Some(watts[i]))
  assert_eq(power.weighted_sum, 864N)
  assert_eq(power.mean(), Some(72.0))
  // Invalidating a value cannot extend the preceding observation.
  let partial = plan.integrate(i => if i == 3 { None } else { Some(watts[i]) })
  assert_eq((partial.covered, partial.missing), (8UL, 5UL))
  assert_eq(partial.mean(), Some(65.0))
  let absent = plan.integrate(_ => None)
  assert_eq((absent.covered, absent.missing, absent.mean()), (0UL, 13UL, None))
}

///|
test "empty intervals, unknown keys, and expired values" {
  let idx = @tickjoin.Index::new([@tickjoin.tick("A", 5)])
  let empty = idx.cover("A", 6, 6).unwrap()
  assert_eq(empty.segments(), [])
  let bad = idx.cover("A", 5, 4)
  guard bad is Err(e) else { fail("reversed interval was accepted") }
  assert_eq((e.start, e.stop), (5L, 4L))
  for
    gap in [
      idx.cover("B", 7, 8),
      idx.cover("A", 7, 8, hold_for=2),
      idx.cover("A", 5, 6, hold_for=0),
      idx.cover("A", 4, 5),
    ] {
    let segment = gap.unwrap()
    assert_eq(segment.segments().length(), 1)
    assert_eq(segment.segments()[0].sample, None)
    assert_eq((segment.covered, segment.missing), (0UL, 1UL))
    assert_eq(segment.integrate(_ => Some(1)).mean(), None)
  }
  let zero = idx.cover("A", 7, 8).unwrap()
  assert_eq(zero.segments()[0].sample.unwrap().distance, 2UL)
  assert_eq(zero.integrate(_ => Some(0)).mean(), Some(0.0))
}

///|
test "coverage and signed integrals across the entire time axis" {
  let lo = @int64.MIN_VALUE
  let hi = @int64.MAX_VALUE
  let idx = @tickjoin.Index::new([
    @tickjoin.tick("k", lo),
    @tickjoin.tick("k", hi),
  ])
  let all = idx.cover("k", lo, hi, hold_for=@uint64.MAX_VALUE).unwrap()
  assert_eq((all.covered, all.missing), (@uint64.MAX_VALUE, 0UL))
  assert_eq(all.integrate(_ => Some(-2)).weighted_sum, -36893488147419103230N)
  assert_eq(
    all.integrate(_ => Some(lo)).weighted_sum,
    -170141183460469231722463931679029329920N,
  )
  let almost = idx.cover("k", 0, hi, hold_for=@uint64.MAX_VALUE - 1).unwrap()
  assert_eq(almost.segments()[0].stop, hi - 1)
  assert_eq(almost.missing, 1UL)
  let split = idx.cover("k", -1, 1, hold_for=0x8000000000000000UL).unwrap()
  assert_eq((split.covered, split.missing), (1UL, 1UL))
}

///|
test "every tick of a partition agrees with an independent row scan" {
  let rows = [
    @tickjoin.tick("A", -2),
    @tickjoin.tick("A", 0),
    @tickjoin.tick("A", 1),
    @tickjoin.tick("B", 0),
  ]
  let mut checks = 0
  for a in rows {
    for b in rows {
      for c in rows {
        let samples = [a, b, c]
        let index = @tickjoin.Index::new(samples)
        for hold in [None, Some(0UL), Some(1UL), Some(2UL), Some(4UL)] {
          for left in -3..<4 {
            for right in left..<4 {
              let start = left.to_int64()
              let stop = right.to_int64()
              let plan = index.cover("A", start, stop, hold_for?=hold).unwrap()
              let mut cursor = start
              let mut covered = 0UL
              for part in plan.segments() {
                assert_eq(part.start, cursor)
                assert_true(part.stop > part.start && part.stop <= stop)
                if part.sample is Some(h) {
                  assert_eq(h.time, samples[h.row].time)
                  assert_eq(
                    h.distance,
                    (cursor - h.time).reinterpret_as_uint64(),
                  )
                }
                while cursor < part.stop {
                  let expected = match
                    scan(
                      @tickjoin.tick("A", cursor),
                      samples,
                      @tickjoin.policy(),
                    ) {
                    Some((row, _, age)) if !(hold is Some(limit) && age >= limit) =>
                      Some(row)
                    _ => None
                  }
                  assert_eq(part.sample.map(s => s.row), expected)
                  if expected is Some(_) {
                    covered += 1
                  }
                  cursor += 1
                  checks += 1
                }
              }
              assert_eq(cursor, stop)
              assert_eq(plan.covered, covered)
              assert_eq(
                plan.covered + plan.missing,
                (stop - start).reinterpret_as_uint64(),
              )
            }
          }
        }
      }
    }
  }
  assert_eq(checks, 17920)
}
