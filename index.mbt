///|
/// An immutable snapshot of sample keys, times and original positions.
pub struct Index {
  priv groups : Map[String, Array[Stamp]]
}

///|
/// Build once for repeated queries. Sorting on row as a secondary key
/// preserves input order at duplicate timestamps on every backend.
pub fn Index::new(samples : Array[Tick]) -> Index {
  let rows : Map[String, Array[Int32]] = Map([])
  for i, sample in samples {
    rows.get_or_init(sample.key, () => []).push(i)
  }
  let groups : Map[String, Array[Stamp]] = Map([])
  for key, group in rows {
    group.sort_by(fn(a, b) {
      let cmp = samples[a].time.compare(samples[b].time)
      if cmp == 0 {
        a.compare(b)
      } else {
        cmp
      }
    })
    let ordered : Array[Stamp] = []
    for row in group {
      let time = samples[row].time
      match ordered.last() {
        Some(prev) if prev.time == time =>
          ordered[ordered.length() - 1] = { ..prev, last: row, }
        _ => ordered.push({ time, first: row, last: row, })
      }
    }
    groups[key] = ordered
  }
  { groups, }
}

///|
/// Return None for a missing group, an empty direction or an expired sample.
pub fn Index::lookup(
  self : Index,
  query : Tick,
  policy~ : Policy = policy(),
) -> Hit? {
  guard self.groups.get(query.key) is Some(group) else { return None }
  let position = group.binary_search_by(s => s.time.compare(query.time))
  pick(group, query.time, position, policy)
}

///|
/// Use the same candidate selection for a lookup and its explanation.
fn pick(
  group : Array[Stamp],
  time : Int64,
  position : Result[Int32, Int32],
  policy : Policy,
) -> Hit? {
  let (prev, next) = match position {
    Ok(i) if policy.allow_exact => (i, i)
    Ok(i) => (i - 1, i + 1)
    Err(i) => (i - 1, i)
  }
  let past = if policy.direction != Forward && prev >= 0 {
    Some(group[prev])
  } else {
    None
  }
  let future = if policy.direction != Backward && next < group.length() {
    Some(group[next])
  } else {
    None
  }
  choose(time, past, future, policy)
}

///|
/// One output slot per event in original order. Inputs need not be sorted.
pub fn asof(
  events : Array[Tick],
  samples : Array[Tick],
  policy~ : Policy = policy(),
) -> Array[Hit?] {
  let index = Index::new(samples)
  events.map(event => index.lookup(event, policy~))
}
