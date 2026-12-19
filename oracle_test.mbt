///|
/// Scan every row. Test inputs here are small so signed subtraction is safe.
/// Rank on (absolute gap, preferred side, arrival). No sorting or search.
fn scan(
  query : @tickjoin.Tick,
  samples : Array[@tickjoin.Tick],
  policy : @tickjoin.Policy,
) -> (Int32, Int64, UInt64)? {
  let mut best : (Int32, Int64, UInt64)? = None
  for i, s in samples {
    if s.key != query.key || (!policy.allow_exact && s.time == query.time) {
      continue
    }
    if (policy.direction == Backward && s.time > query.time) ||
      (policy.direction == Forward && s.time < query.time) {
      continue
    }
    let delta = (s.time - query.time).abs().reinterpret_as_uint64()
    if policy.tolerance is Some(allowed) && delta > allowed {
      continue
    }
    let replace = match best {
      None => true
      Some((_, t, d)) if d == delta =>
        if t == s.time {
          s.time < query.time ||
          (s.time == query.time && policy.direction != Forward)
        } else if policy.tie == Earlier {
          s.time < t
        } else {
          s.time > t
        }
      Some((_, _, d)) => delta < d
    }
    if replace {
      best = Some((i, s.time, delta))
    }
  }
  best
}

///|
fn options_for_test() -> Array[@tickjoin.Policy] {
  let choices = []
  for direction in [@tickjoin.Backward, Forward, Nearest] {
    for allow_exact in [true, false] {
      let ties = if direction == Nearest {
        [@tickjoin.Earlier, Later]
      } else {
        [@tickjoin.Earlier]
      }
      for tie in ties {
        choices.push(@tickjoin.policy(direction~, allow_exact~, tie~))
        for tolerance in [0UL, 1UL, 2UL] {
          choices.push(
            @tickjoin.policy(direction~, allow_exact~, tie~, tolerance~),
          )
        }
      }
    }
  }
  choices
}

///|
test "all four-row sequences over two keys and three times match a scan" {
  let domain : Array[@tickjoin.Tick] = []
  for key in ["a", "b"] {
    for time in [-2L, 0L, 2L] {
      domain.push(@tickjoin.tick(key, time))
    }
  }
  let options = options_for_test()
  let mut checked = 0
  for a in domain {
    for b in domain {
      for c in domain {
        for d in domain {
          let samples = [a, b, c, d]
          let index = @tickjoin.Index::new(samples)
          for key in ["a", "b"] {
            for t in -3..<4 {
              let q = @tickjoin.tick(key, t.to_int64())
              for policy in options {
                let got = index
                  .lookup(q, policy~)
                  .map(h => (h.row, h.time, h.distance))
                let expected = scan(q, samples, policy)
                if got != expected {
                  fail(@debug.to_string((samples, q, policy, expected, got)))
                }
                checked += 1
              }
            }
          }
        }
      }
    }
  }
  assert_eq(checked, 580608)
}
