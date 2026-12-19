///|
/// The input whose timestamps decrease.
#derive(Eq, Debug)
pub(all) enum Input {
  Events
  Samples
}

///|
/// The first row that precedes the time on its previous row.
#derive(Eq, Debug)
pub struct OrderError {
  input : Input
  row : Int32
  previous : Int64
  time : Int64
}

///|
fn out_of_order(rows : Array[Tick], input : Input) -> OrderError? {
  for i in 1..<rows.length() {
    if rows[i].time < rows[i - 1].time {
      return Some({
        input,
        row: i,
        previous: rows[i - 1].time,
        time: rows[i].time,
      })
    }
  }
  None
}

///|
/// Match two globally time-sorted inputs in linear time. Keys may interleave.
/// Validate both complete inputs, even tails not visited by the scan.
pub fn merge_sorted(
  events : Array[Tick],
  samples : Array[Tick],
  policy~ : Policy = policy(),
) -> Result[Array[Hit?], OrderError] {
  if out_of_order(events, Events) is Some(err) {
    return Err(err)
  }
  if out_of_order(samples, Samples) is Some(err) {
    return Err(err)
  }
  let output : Array[Hit?] = Array::make(events.length(), None)
  if policy.direction != Forward {
    let seen : Map[String, Int32] = Map([])
    let mut j = 0
    for i, e in events {
      while j < samples.length() {
        let s = samples[j]
        if s.time > e.time || (!policy.allow_exact && s.time == e.time) {
          break
        }
        seen[s.key] = j
        j += 1
      }
      if seen.get(e.key) is Some(row) {
        let time = samples[row].time
        let h : Hit = { row, time, distance: span(time, e.time), }
        output[i] = select_hit(Some(h), None, policy)
      }
    }
  }
  // Reversing both scans also reverses the update order of equal-time
  // observations. The first row of each timestamp is now the last one seen.
  if policy.direction != Backward {
    let seen : Map[String, Int32] = Map([])
    let mut j = samples.length() - 1
    for i = events.length() - 1; i >= 0; i = i - 1 {
      let e = events[i]
      while j >= 0 {
        let s = samples[j]
        if s.time < e.time || (!policy.allow_exact && s.time == e.time) {
          break
        }
        seen[s.key] = j
        j -= 1
      }
      if seen.get(e.key) is Some(row) {
        let time = samples[row].time
        let h : Hit = { row, time, distance: span(e.time, time), }
        output[i] = select_hit(output[i], Some(h), policy)
      }
    }
  }
  Ok(output)
}
