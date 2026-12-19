///|
/// Why a query did not return a row. TooFar carries the rejected candidate,
/// not a match. ExactExcluded applies only when no other legal row remains.
#derive(Eq, Debug)
pub(all) enum Miss {
  UnknownKey
  NoCandidate
  ExactExcluded
  TooFar(Hit)
}

///|
/// The two ends of a set of same-key observations at the query time.
/// Intervening source rows need not have the same key or time.
#derive(Eq, Debug)
pub struct SameTime {
  first : Int32
  last : Int32
}

///|
/// Neighbors before applying direction and distance restrictions. Only an
/// Ok result is a selected row.
#derive(Eq, Debug)
pub struct Explanation {
  before : Hit?
  same : SameTime?
  after : Hit?
  result : Result[Hit, Miss]
}

///|
fn classify(
  group : Array[Stamp],
  time : Int64,
  position : Result[Int32, Int32],
  options : Policy,
) -> Result[Hit, Miss] {
  let candidate = pick(group, time, position, { ..options, tolerance: None, })
  match candidate {
    Some(hit) if options.tolerance is Some(limit) && hit.distance > limit =>
      Err(TooFar(hit))
    Some(hit) => Ok(hit)
    None if position is Ok(_) && !options.allow_exact => Err(ExactExcluded)
    None => Err(NoCandidate)
  }
}

///|
/// Inspect a decision in one binary search. Before is strictly earlier
/// (last row) and after is strictly later (first row), even in strict mode.
pub fn Index::explain(
  self : Index,
  query : Tick,
  policy~ : Policy = policy(),
) -> Explanation {
  guard self.groups.get(query.key) is Some(group) else {
    return { before: None, same: None, after: None, result: Err(UnknownKey), }
  }
  let t = query.time
  let found = group.binary_search_by(s => s.time.compare(t))
  let (prev, same, next) = match found {
    Ok(i) => {
      let at = group[i]
      (i - 1, Some(SameTime::{ first: at.first, last: at.last, }), i + 1)
    }
    Err(i) => (i - 1, None, i)
  }
  let before = if prev >= 0 {
    let s = group[prev]
    Some(Hit::{ row: s.last, time: s.time, distance: span(s.time, t), })
  } else {
    None
  }
  let after = if next < group.length() {
    let s = group[next]
    Some(Hit::{ row: s.first, time: s.time, distance: span(t, s.time), })
  } else {
    None
  }
  { before, same, after, result: classify(group, t, found, policy), }
}

///|
/// Counts for a single distance limit. Each input event is counted once.
#derive(Eq, Debug)
pub struct Counts {
  earlier : Int32
  same : Int32
  later : Int32
  unknown_key : Int32
  no_candidate : Int32
  exact_excluded : Int32
  too_far : Int32
}

///|
/// Total accepted rows across the three time relations.
pub fn Counts::matched(self : Counts) -> Int32 {
  self.earlier + self.same + self.later
}

///|
priv struct Step {
  distance : UInt64
  accepted : Int32
  earlier : Int32
  later : Int32
}

///|
/// A cumulative distance distribution for one direction, exact-match
/// rule and tie preference. Its thresholds can be queried repeatedly.
pub struct GapProfile {
  policy : Policy
  priv steps : Array[Step]
  priv possible : Int32
  priv unknown : Int32
  priv absent : Int32
  priv excluded : Int32
}

///|
/// Find each event's best legal candidate ignoring the distance cutoff,
/// then sort the gaps once. Changing the cutoff only accepts or rejects
/// that same candidate.
pub fn Index::profile(
  self : Index,
  events : Array[Tick],
  policy~ : Policy = policy(),
) -> GapProfile {
  let mut unknown = 0
  let mut absent = 0
  let mut excluded = 0
  let gaps : Array[(UInt64, Int32)] = []
  for e in events {
    guard self.groups.get(e.key) is Some(group) else {
      unknown += 1
      continue
    }
    let found = group.binary_search_by(s => s.time.compare(e.time))
    match classify(group, e.time, found, policy) {
      Ok(h) | Err(TooFar(h)) => gaps.push((h.distance, h.time.compare(e.time)))
      Err(ExactExcluded) => excluded += 1
      Err(NoCandidate) => absent += 1
      Err(UnknownKey) => unknown += 1
    }
  }
  gaps.sort_by((a, b) => a.0.compare(b.0))
  let mut earlier = 0
  let mut later = 0
  let steps = []
  for i, pair in gaps {
    let (distance, side) = pair
    if side < 0 {
      earlier += 1
    }
    if side > 0 {
      later += 1
    }
    if i + 1 == gaps.length() || gaps[i + 1].0 != distance {
      steps.push(Step::{ distance, accepted: i + 1, earlier, later, })
    }
  }
  { policy, steps, possible: gaps.length(), unknown, absent, excluded, }
}

///|
/// Count outcomes at the original limit or an explicit replacement limit.
/// A maximum UInt64 distance includes every reachable candidate.
pub fn GapProfile::counts(self : GapProfile, tolerance? : UInt64) -> Counts {
  let cutoff = match tolerance {
    Some(_) => tolerance
    None => self.policy.tolerance
  }
  let i = match cutoff {
    None => self.steps.length() - 1
    Some(t) =>
      match self.steps.binary_search_by(s => s.distance.compare(t)) {
        Ok(i) => i
        Err(i) => i - 1
      }
  }
  let (accepted, earlier, later) = if i >= 0 {
    let step = self.steps[i]
    (step.accepted, step.earlier, step.later)
  } else {
    (0, 0, 0)
  }
  {
    earlier,
    same: accepted - earlier - later,
    later,
    unknown_key: self.unknown,
    no_candidate: self.absent,
    exact_excluded: self.excluded,
    too_far: self.possible - accepted,
  }
}

///|
/// Smallest inclusive limit that matches at least the requested number
/// of events, independent of the original cutoff. None means unreachable.
pub fn GapProfile::min_tolerance(
  self : GapProfile,
  requested : UInt32,
) -> UInt64? {
  if requested == 0U {
    return Some(0UL)
  }
  if requested > self.possible.reinterpret_as_uint() {
    return None
  }
  let i = match
    self.steps.binary_search_by(s => {
      s.accepted.compare(requested.reinterpret_as_int())
    }) {
    Ok(i) | Err(i) => i
  }
  Some(self.steps[i].distance)
}
