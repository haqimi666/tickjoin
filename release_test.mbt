///|
test "single-direction duplicates release one end, nearest needs both" {
  for direction in [@tickjoin.Backward, Forward, Nearest] {
    let s = @tickjoin.Stream::new(direction~, tolerance=2, max_stamps=1)
    let removed = [99]
    for i in 0..<4 {
      assert_eq(
        s.push(Samples, @tickjoin.tick("x", 4), released=removed),
        Ok(i),
      )
    }
    let (expected, live) = match direction {
      Backward => ([99, 0, 1, 2], 1)
      Forward => ([99, 1, 2, 3], 1)
      Nearest => ([99, 1, 2], 2)
    }
    assert_eq(removed, expected)
    assert_eq(s.progress().retained_rows, live)
    assert_eq(
      s.push(Samples, @tickjoin.tick("x", 7), released=removed),
      Err(Capacity(Samples)),
    )
    assert_eq(removed, expected)
    removed.clear()
    for t in [3L, 4L, 5L] {
      ignore(s.push(Events, @tickjoin.tick("x", t), released=removed).unwrap())
    }
    assert_eq(removed, [])
    let results = s.finish(released=removed)
    let ids = results.map(r => r.hit.map(h => h.row))
    match direction {
      Backward => {
        assert_eq(ids, [None, Some(3), Some(3)])
        assert_eq(removed, [3])
      }
      Forward => {
        assert_eq(ids, [Some(0), Some(0), None])
        assert_eq(removed, [0])
      }
      Nearest => {
        assert_eq(ids, [Some(0), Some(3), Some(3)])
        assert_eq(removed, [0, 3])
      }
    }
    assert_eq(s.progress().retained_rows, 0)
    removed.clear()
    assert_eq(s.finish(released=removed), [])
    assert_eq(
      s.push(Samples, @tickjoin.tick("x", 9), released=removed),
      Err(Closed),
    )
    assert_eq(removed, [])
  }
}

///|
test "immediate expiry and rejected data have distinct effects on payloads" {
  let s = @tickjoin.Stream::new(tolerance=2)
  let gone = []
  assert_eq(s.advance(Events, 8, released=gone), Ok([]))
  let item = @tickjoin.tick("", 6)
  assert_eq(s.push(Samples, item, released=gone), Ok(0))
  assert_eq(gone, [0])
  assert_eq(s.progress().retained_rows, 0)
  assert_eq(s.advance(Samples, 7, released=gone), Ok([]))
  assert_true(s.push(Samples, item, released=gone) is Err(Late(_, ..)))
  assert_true(s.advance(Samples, 5, released=gone) is Err(Regression(_, ..)))
  assert_eq(gone, [0])
}

///|
test "drop payloads after each call, then check all hits against the complete log" {
  let mut accepted = 0
  for p in options_for_test() {
    guard p.tolerance is Some(tolerance) else { continue }
    let rng : Draw = { state: 517U, }
    let s = @tickjoin.Stream::new(
      direction=p.direction,
      allow_exact=p.allow_exact,
      tolerance~,
      tie=p.tie,
    )
    let events = []
    let samples = []
    let values : Map[Int32, String] = Map([])
    let released = []
    let emitted = []
    let mut freed = 0
    let consume = fn(out : Array[@tickjoin.Emission]) raise {
      for e in out {
        if e.hit is Some(h) {
          assert_eq(values.get(h.row), Some("reading-" + h.row.to_string()))
        }
        emitted.push(e)
      }
      for id in released {
        assert_true(values.contains(id))
        values.remove(id)
        freed += 1
      }
      released.clear()
      let status = s.progress()
      assert_eq(values.length(), status.retained_rows)
      assert_eq(values.length() + freed, status.accepted_samples)
      let scale = if p.direction == Nearest { 2 } else { 1 }
      assert_true(values.length() <= scale * status.retained_stamps)
    }
    for batch in 0..<90 {
      let start = batch * 2 - 23
      for _ in 0..<4 {
        let event = rng.item(start)
        assert_eq(s.push(Events, event, released~), Ok(events.length()))
        events.push(event)
        let sample = rng.item(start)
        for _ in 0..<3 {
          let row = s.push(Samples, sample, released~).unwrap()
          assert_eq(row, samples.length())
          samples.push(sample)
          values[row] = "reading-" + row.to_string()
          consume([])
          accepted += 1
        }
      }
      let through = (start + 1).to_int64()
      consume(s.advance(Samples, through, released~).unwrap())
      consume(s.advance(Events, through, released~).unwrap())
    }
    consume(s.finish(released~))
    assert_eq(values.length(), 0)
    assert_eq(emitted.length(), events.length())
    let expected = @tickjoin.asof(events, samples, policy=p)
    for e in emitted {
      assert_eq(e.hit, expected[e.event_row])
    }
    assert_eq(freed, samples.length())
  }
  assert_eq(accepted, 25920)
}

///|
test "a stalled input retains only the first and last of 100000 revisions" {
  let s = @tickjoin.Stream::new(
    direction=Nearest,
    tolerance=1,
    max_pending=2,
    max_stamps=1,
  )
  assert_eq(s.push(Events, @tickjoin.tick("v", 3)), Ok(0))
  assert_eq(s.push(Events, @tickjoin.tick("v", 4)), Ok(1))
  let point = @tickjoin.tick("v", 4)
  let released = []
  for row in 0..<100000 {
    assert_eq(s.push(Samples, point, released~), Ok(row))
    if row >= 2 {
      assert_eq(released.length(), 1)
      assert_eq(released[0], row - 1)
    } else {
      assert_eq(released.length(), 0)
    }
    released.clear()
  }
  let pending = s.progress()
  assert_eq((pending.retained_stamps, pending.retained_rows), (1, 2))
  assert_eq((pending.events_through, pending.samples_through), (None, None))
  let last = s.finish(released~)
  assert_eq(last.map(r => r.hit.unwrap().row), [0, 99999])
  assert_eq(released, [0, 99999])
  assert_eq(s.progress().retained_rows, 0)
}
