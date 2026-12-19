///|
/// Repeatable small inputs. Use a different order of arrivals and
/// watermark advances on each pass, independent of the selection policy.
priv struct Draw {
  mut state : UInt32
}

///|
fn Draw::below(self : Draw, n : UInt32) -> Int32 {
  self.state = self.state * 1664525U + 1013904223U
  ((self.state >> 8) % n).reinterpret_as_int()
}

///|
fn Draw::item(self : Draw, start : Int32) -> @tickjoin.Tick {
  let key = ["k", "", "通道"][self.below(3)]
  @tickjoin.tick(key, (start + self.below(7)).to_int64())
}

///|
test "interleaved watermarks emit exactly the stable prefix of the offline join" {
  let mut compared = 0
  for options in options_for_test() {
    guard options.tolerance is Some(tolerance) else { continue }
    for seed in 1..<65 {
      let rng : Draw = { state: seed.reinterpret_as_uint(), }
      let s = @tickjoin.Stream::new(
        tolerance~,
        direction=options.direction,
        allow_exact=options.allow_exact,
        tie=options.tie,
      )
      let events = []
      let samples = []
      let emitted = []
      for batch in 0..<9 {
        let start = batch * 3 - 12
        for _ in 0..<4 {
          let event = rng.item(start)
          let sample = rng.item(start)
          if rng.below(2) == 0 {
            assert_eq(s.push(Events, event), Ok(events.length()))
            assert_eq(s.push(Samples, sample), Ok(samples.length()))
          } else {
            assert_eq(s.push(Samples, sample), Ok(samples.length()))
            assert_eq(s.push(Events, event), Ok(events.length()))
          }
          events.push(event)
          samples.push(sample)
        }
        let order = if rng.below(2) == 0 {
          [@tickjoin.Events, Samples]
        } else {
          [@tickjoin.Samples, Events]
        }
        for input in order {
          let through = (start + rng.below(3)).to_int64()
          let out = s.advance(input, through).unwrap()
          for e in out {
            emitted.push(e)
          }
          let progress = s.progress()
          let mut stable = 0
          if progress.events_through is Some(left) &&
            progress.samples_through is Some(right) {
            let ahead = if options.direction == Backward {
              0L
            } else {
              tolerance.reinterpret_as_int64()
            }
            for e in events {
              if e.time <= left && e.time + ahead <= right {
                stable += 1
              }
            }
          }
          assert_eq(emitted.length(), stable)
          assert_eq(progress.pending_events + stable, events.length())
        }
      }
      for e in s.finish() {
        emitted.push(e)
      }
      assert_eq(emitted.length(), events.length())
      for i, e in emitted {
        assert_eq(e.event, events[e.event_row])
        if i > 0 {
          let prev = emitted[i - 1]
          assert_true(
            prev.event.time < e.event.time ||
            (prev.event.time == e.event.time && prev.event_row < e.event_row),
          )
        }
        let ref_hit = scan(e.event, samples, options)
        let got = e.hit.map(h => (h.row, h.time, h.distance))
        if got != ref_hit {
          fail(@debug.to_string((seed, e, options, ref_hit)))
        }
        compared += 1
      }
    }
  }
  assert_eq(compared, 55296)
}
