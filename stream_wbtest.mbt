///|
test "the last representable input counts do not wrap" {
  let s = Stream::new(tolerance=0)
  s.next_event = @int.MAX_VALUE - 1
  s.next_sample = @int.MAX_VALUE - 1
  let x = tick("", @int64.MIN_VALUE)
  assert_eq(s.push(Events, x), Ok(@int.MAX_VALUE - 1))
  assert_eq(s.push(Samples, x), Ok(@int.MAX_VALUE - 1))
  let before = s.progress()
  assert_eq(s.push(Events, x), Err(RowLimit(Events)))
  assert_eq(s.push(Samples, x), Err(RowLimit(Samples)))
  assert_eq(s.progress(), before)
  let rows = s.finish()
  assert_eq(rows[0].event_row, @int.MAX_VALUE - 1)
  assert_eq(rows[0].hit.unwrap().row, @int.MAX_VALUE - 1)
}

///|
test "eviction clears both indexes including keys with no remaining stamps" {
  let s = Stream::new(direction=Forward, tolerance=2)
  for i in 0..<128 {
    let key = i.to_string()
    for t in [2L, 1L, 2L, 3L] {
      ignore(s.push(Samples, tick(key, t)).unwrap())
    }
  }
  assert_eq(s.retained, 384)
  assert_eq(s.by_time.length(), 3)
  assert_eq(s.groups.length(), 128)
  assert_eq(s.advance(Events, 2), Ok([]))
  assert_eq(s.retained, 128)
  assert_eq(s.by_time.length(), 1)
  assert_eq(s.advance(Events, 3), Ok([]))
  assert_eq(s.retained, 0)
  assert_eq(s.by_time.length(), 0)
  assert_eq(s.groups.length(), 0)
}
