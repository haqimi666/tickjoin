///|
test "an expired candidate is evidence and never a selected row" {
  let index = @tickjoin.Index::new([
    @tickjoin.tick("a", 10),
    @tickjoin.tick("a", 8),
    @tickjoin.tick("a", 8),
    @tickjoin.tick("a", 12),
    @tickjoin.tick("a", 10),
    @tickjoin.tick("a", 12),
  ])
  let q = @tickjoin.tick("a", 10)
  let p = @tickjoin.policy(
    direction=Nearest,
    allow_exact=false,
    tie=Later,
    tolerance=1,
  )
  let why = index.explain(q, policy=p)
  assert_eq(why.before.unwrap().row, 2)
  assert_eq(why.after.unwrap().row, 3)
  assert_eq((why.same.unwrap().first, why.same.unwrap().last), (0, 4))
  assert_eq(why.result, Err(TooFar(why.after.unwrap())))
  assert_eq(index.lookup(q, policy=p), None)
  assert_eq(index.explain(q).result.unwrap().row, 4)
  assert_eq(
    index.explain(q, policy=@tickjoin.policy(direction=Forward)).result.unwrap().row,
    0,
  )
  let strict = @tickjoin.policy(allow_exact=false)
  assert_eq(
    index.explain(@tickjoin.tick("a", 8), policy=strict).result,
    Err(ExactExcluded),
  )
  assert_eq(
    index.explain(@tickjoin.tick("a", 7), policy=strict).result,
    Err(NoCandidate),
  )
  assert_eq(
    index.explain(@tickjoin.tick("b", 8), policy=strict).result,
    Err(UnknownKey),
  )
}

///|
test "tied thresholds, unreachable rows and the largest possible gap" {
  let low = @tickjoin.tick("z", @int64.MIN_VALUE)
  let high = @tickjoin.tick("z", @int64.MAX_VALUE)
  let rows = [high, low, high, @tickjoin.tick("missing", 0)]
  let index = @tickjoin.Index::new([low])
  let profile = index.profile(rows, policy=@tickjoin.policy(tolerance=0))
  rows.clear()
  assert_eq(profile.counts().matched(), 1)
  assert_eq(profile.counts(tolerance=@uint64.MAX_VALUE - 1).too_far, 2)
  assert_eq(profile.counts(tolerance=@uint64.MAX_VALUE).earlier, 2)
  assert_eq(profile.min_tolerance(0), Some(0UL))
  assert_eq(profile.min_tolerance(1), Some(0UL))
  assert_eq(profile.min_tolerance(2), Some(@uint64.MAX_VALUE))
  assert_eq(profile.min_tolerance(3), Some(@uint64.MAX_VALUE))
  assert_eq(profile.min_tolerance(4), None)
  assert_eq(profile.min_tolerance(4294967295U), None)
  let empty = index.profile([])
  assert_eq(empty.min_tolerance(1), None)
  assert_eq(empty.counts().matched(), 0)
}

///|
test "explanations and profile cutoffs agree with direct row scans" {
  let rng : Draw = { state: 8109U, }
  let mut checks = 0
  for _ in 0..<40 {
    let samples = Array::makei(rng.below(25), _ => rng.item(-3))
    let events = Array::makei(20, _ => rng.item(rng.below(6) - 6))
    events.push(@tickjoin.tick("unseen", 1))
    let index = @tickjoin.Index::new(samples)
    for p in options_for_test() {
      let profile = index.profile(events, policy=p)
      let gaps = []
      for event in events {
        let got = index.explain(event, policy=p)
        let selected = match got.result {
          Ok(h) => Some(h)
          Err(_) => None
        }
        assert_eq(selected, index.lookup(event, policy=p))
        let wide = @tickjoin.policy(
          direction=p.direction,
          allow_exact=p.allow_exact,
          tie=p.tie,
        )
        if scan(event, samples, wide) is Some((_, _, d)) {
          gaps.push(d)
        }
      }
      gaps.sort()
      for i in 0..<events.length() {
        let expected = if i < gaps.length() { Some(gaps[i]) } else { None }
        assert_eq(
          profile.min_tolerance((i + 1).reinterpret_as_uint()),
          expected,
        )
      }
      for limit in [0UL, 1UL, 2UL, 3UL, 5UL, @uint64.MAX_VALUE] {
        let counts = profile.counts(tolerance=limit)
        let options = @tickjoin.policy(
          direction=p.direction,
          allow_exact=p.allow_exact,
          tie=p.tie,
          tolerance=limit,
        )
        let mut past = 0
        let mut at = 0
        let mut future = 0
        let mut unknown = 0
        let mut excluded = 0
        let mut missing = 0
        let mut far = 0
        for e in events {
          match scan(e, samples, options) {
            Some((_, t, _)) if t < e.time => past += 1
            Some((_, t, _)) if t > e.time => future += 1
            Some(_) => at += 1
            None => {
              let unrestricted = @tickjoin.policy(
                direction=p.direction,
                allow_exact=p.allow_exact,
                tie=p.tie,
              )
              if scan(e, samples, unrestricted) is Some(_) {
                far += 1
              } else if samples.contains(e) {
                excluded += 1
              } else if samples.any(s => s.key == e.key) {
                missing += 1
              } else {
                unknown += 1
              }
            }
          }
          checks += 1
        }
        assert_eq(
          (counts.earlier, counts.same, counts.later),
          (past, at, future),
        )
        assert_eq(
          (
            counts.unknown_key,
            counts.exact_excluded,
            counts.no_candidate,
            counts.too_far,
          ),
          (unknown, excluded, missing, far),
        )
        assert_eq(counts.matched(), past + at + future)
        if p.tolerance == Some(limit) ||
          (p.tolerance is None && limit == @uint64.MAX_VALUE) {
          assert_eq(counts, profile.counts())
        }
      }
    }
  }
  assert_eq(checks, 161280)
}
