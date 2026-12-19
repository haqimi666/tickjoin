///|
test "a future event watermark cannot erase a pending event's past" {
  let s = @tickjoin.Stream::new(tolerance=3)
  assert_eq(s.push(Samples, @tickjoin.tick("x", 7)), Ok(0))
  assert_eq(s.push(Events, @tickjoin.tick("x", 10)), Ok(0))
  assert_eq(s.advance(Events, 1000), Ok([]))
  assert_eq(s.advance(Samples, 9), Ok([]))
  let p = s.progress()
  assert_eq((p.pending_events, p.retained_stamps), (1, 1))
  let results = s.advance(Samples, 10).unwrap()
  assert_eq(results[0].hit.unwrap().row, 0)
  assert_eq(results[0].hit.unwrap().distance, 3UL)
  assert_eq(s.progress().retained_stamps, 0)
  // A first arrival at 990 cannot affect any future event but has a row.
  assert_eq(s.push(Samples, @tickjoin.tick("x", 990)), Ok(1))
  assert_eq(s.progress().retained_stamps, 0)
  assert_eq(s.push(Samples, @tickjoin.tick("x", 998)), Ok(2))
  assert_eq(s.progress().retained_stamps, 1)
  assert_eq(s.push(Events, @tickjoin.tick("x", 1001)), Ok(1))
  assert_eq(s.finish()[0].hit.unwrap().row, 2)
  assert_eq(s.progress().retained_stamps, 0)
}

///|
test "newer evidence is accepted only while its own input remains open" {
  let s = @tickjoin.Stream::new(tolerance=4, direction=Nearest, tie=Later)
  let event = @tickjoin.tick("x", 20)
  assert_eq(s.push(Events, event), Ok(0))
  assert_eq(s.push(Samples, @tickjoin.tick("x", 16)), Ok(0))
  assert_eq(s.advance(Samples, 23), Ok([]))
  assert_eq(s.advance(Events, 20), Ok([]))
  let before = s.progress()
  assert_eq(s.push(Events, event), Err(Late(Events, time=20, through=20)))
  assert_eq(s.push(Samples, event), Err(Late(Samples, time=20, through=23)))
  assert_eq(
    s.advance(Samples, 22),
    Err(Regression(Samples, previous=23, through=22)),
  )
  assert_eq(s.progress(), before)
  assert_eq(s.push(Samples, @tickjoin.tick("x", 24)), Ok(1))
  let out = s.advance(Samples, 24).unwrap()
  assert_eq(out.length(), 1)
  assert_eq(out[0].hit.unwrap().row, 1)
  assert_eq(s.advance(Samples, 24), Ok([]))
  assert_eq(s.finish(), [])
  assert_eq(s.finish(), [])
  assert_eq(s.push(Events, event), Err(Closed))
  assert_eq(s.advance(Samples, 25), Err(Closed))
  assert_true(s.progress().closed)
}

///|
test "capacity counts unique stamps and never drops an accepted row" {
  let s = @tickjoin.Stream::new(tolerance=0, max_pending=1, max_stamps=1)
  let first = @tickjoin.tick("motor", 7)
  let next = @tickjoin.tick("other", 8)
  assert_eq(s.push(Samples, first), Ok(0))
  assert_eq(s.push(Events, first), Ok(0))
  let full = s.progress()
  assert_eq(s.push(Events, next), Err(Capacity(Events)))
  assert_eq(s.push(Samples, next), Err(Capacity(Samples)))
  assert_eq(s.progress(), full)
  assert_eq(s.push(Samples, first), Ok(1))
  assert_eq(s.advance(Events, 7), Ok([]))
  assert_eq(s.advance(Samples, 7).unwrap()[0].hit.unwrap().row, 1)
  assert_eq(s.push(Samples, next), Ok(2))
  assert_eq(s.push(Events, next), Ok(1))
  assert_eq(s.finish()[0].hit.unwrap().row, 2)
  let empty = @tickjoin.Stream::new(tolerance=0, max_pending=0, max_stamps=0)
  assert_eq(empty.push(Samples, first), Err(Capacity(Samples)))
  assert_eq(empty.push(Events, first), Err(Capacity(Events)))
  assert_eq(empty.advance(Events, @int64.MAX_VALUE), Ok([]))
  assert_eq(empty.push(Samples, first), Ok(0))
}

///|
test "advance clamps lookahead at the final signed tick" {
  let lo = @int64.MIN_VALUE
  let hi = @int64.MAX_VALUE
  let s = @tickjoin.Stream::new(direction=Forward, tolerance=@uint64.MAX_VALUE)
  for t in [hi, lo, 0L, hi] {
    ignore(s.push(Events, @tickjoin.tick("k", t)).unwrap())
  }
  assert_eq(s.advance(Events, hi), Ok([]))
  assert_eq(s.advance(Samples, hi - 1), Ok([]))
  assert_eq(s.push(Samples, @tickjoin.tick("k", hi)), Ok(0))
  assert_eq(s.push(Samples, @tickjoin.tick("k", hi)), Ok(1))
  let out = s.advance(Samples, hi).unwrap()
  assert_eq(out.map(e => e.event_row), [1, 2, 0, 3])
  assert_eq(out[0].hit.unwrap().distance, @uint64.MAX_VALUE)
  assert_eq(out.map(e => e.hit.unwrap().row), [0, 0, 0, 0])
  assert_eq(s.progress().retained_stamps, 0)
  let back = @tickjoin.Stream::new(tolerance=@uint64.MAX_VALUE)
  assert_eq(back.push(Samples, @tickjoin.tick("z", lo)), Ok(0))
  assert_eq(back.advance(Events, hi - 1), Ok([]))
  assert_eq(back.push(Events, @tickjoin.tick("z", hi)), Ok(0))
  assert_eq(back.finish()[0].hit.unwrap().distance, @uint64.MAX_VALUE)
}

///|
test "recurring progress bounds retained state on long streams" {
  let s = @tickjoin.Stream::new(
    tolerance=5,
    direction=Nearest,
    max_pending=6,
    max_stamps=11,
  )
  let mut emitted = 0
  for i in 0..<10000 {
    let t = i.to_int64()
    let tick = @tickjoin.tick((i % 64).to_string(), t)
    assert_eq(s.push(Samples, tick), Ok(i))
    assert_eq(s.push(Events, tick), Ok(i))
    assert_eq(s.advance(Events, t), Ok([]))
    let batch = s.advance(Samples, t).unwrap()
    if i >= 5 {
      assert_eq(batch.length(), 1)
      assert_eq(batch[0].hit.unwrap().row, i - 5)
      emitted += 1
    }
    assert_true(s.progress().pending_events <= 5)
    assert_true(s.progress().retained_stamps <= 10)
  }
  assert_eq(emitted + s.finish().length(), 10000)
  assert_eq(s.progress().retained_stamps, 0)
}

///|
test "strict forward at capacity keeps a slot for the first usable sample" {
  for before in [true, false] {
    let s = @tickjoin.Stream::new(
      direction=Forward,
      allow_exact=false,
      tolerance=1,
      max_stamps=1,
    )
    let at = @tickjoin.tick("k", 10)
    assert_eq(s.push(Events, at), Ok(0))
    if before {
      assert_eq(s.push(Samples, at), Ok(0))
    }
    assert_eq(s.advance(Events, 10), Ok([]))
    if !before {
      assert_eq(s.push(Samples, at), Ok(0))
    }
    assert_eq(s.advance(Samples, 10), Ok([]))
    assert_eq(s.progress().retained_stamps, 0)
    assert_eq(s.push(Samples, @tickjoin.tick("k", 11)), Ok(1))
    let out = s.advance(Samples, 11).unwrap()
    assert_eq(out[0].hit.unwrap().row, 1)
  }
}

///|
test "a closed event input narrows the sample range on both sides" {
  let s = @tickjoin.Stream::new(
    direction=Nearest,
    allow_exact=false,
    tolerance=2,
    max_stamps=5,
  )
  for t in [7L, 8L, 10L, 12L, 13L] {
    ignore(s.push(Samples, @tickjoin.tick("k", t)).unwrap())
  }
  assert_eq(s.push(Events, @tickjoin.tick("k", 10)), Ok(0))
  assert_eq(s.advance(Events, @int64.MAX_VALUE), Ok([]))
  // 7 and 13 expired. Strict nearest also excludes the interior 10.
  assert_eq(s.progress().retained_stamps, 2)
  assert_eq(s.push(Samples, @tickjoin.tick("k", 11)), Ok(5))
  assert_eq(s.advance(Samples, 12).unwrap()[0].hit.unwrap().row, 5)
  assert_eq(s.progress().retained_stamps, 0)
}

///|
test "strict candidates without a representable event consume no capacity" {
  for
    (direction, time) in [
      (@tickjoin.Backward, @int64.MAX_VALUE),
      (Forward, @int64.MIN_VALUE),
    ] {
    let s = @tickjoin.Stream::new(
      direction~,
      tolerance=@uint64.MAX_VALUE,
      allow_exact=false,
      max_stamps=0,
    )
    assert_eq(s.push(Samples, @tickjoin.tick("z", time)), Ok(0))
    assert_eq(s.push(Samples, @tickjoin.tick("z", 0)), Err(Capacity(Samples)))
  }
}
