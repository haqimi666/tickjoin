///|
/// Cumulative values just before a reading begins. Only nonempty spans
/// with a known reading occupy storage. Gaps between them contribute zero.
priv struct Reading {
  start : Int64
  stop : Int64
  value : BigInt
  prior_sum : BigInt
  prior_ticks : UInt64
}

///|
/// An immutable integral index for repeated windows of one key.
pub struct Meter {
  priv readings : Array[Reading]
}

///|
/// Prepare a snapshot for many range queries. Visit the last row at each
/// distinct time with a positive lifetime, in time order. A missing value
/// still ends the previous reading. The callback is not stored.
pub fn Index::meter(
  self : Index,
  key : String,
  value : (Int32) -> Int64?,
  hold_for? : UInt64,
) -> Meter {
  let readings = []
  guard self.groups.get(key) is Some(group) && hold_for != Some(0UL) else {
    return { readings, }
  }
  let mut prior_sum = 0N
  let mut prior_ticks = 0UL
  for i, stamp in group {
    let start = stamp.time
    let cut = if i + 1 < group.length() {
      group[i + 1].time
    } else {
      @int64.MAX_VALUE
    }
    let stop = expiry(start, cut, hold_for)
    if stop == start {
      continue
    }
    guard value(stamp.last) is Some(number) else { continue }
    let reading = @bigint.BigInt::from_int64(number)
    readings.push(Reading::{
      start,
      stop,
      value: reading,
      prior_sum,
      prior_ticks,
    })
    let width = span(start, stop)
    prior_sum = prior_sum + reading * @bigint.BigInt::from_uint64(width)
    prior_ticks += width
  }
  { readings, }
}

///|
/// Sum over [-2^63, time). The prefix may end in the middle of a reading
/// or in a gap following it.
fn Meter::prefix(self : Meter, time : Int64) -> (BigInt, UInt64) {
  let i = match self.readings.binary_search_by(r => r.start.compare(time)) {
    Ok(i) => {
      let r = self.readings[i]
      return (r.prior_sum, r.prior_ticks)
    }
    Err(0) => return (0N, 0UL)
    Err(i) => i - 1
  }
  let r = self.readings[i]
  let width = span(r.start, time.min(r.stop))
  (
    r.prior_sum + r.value * @bigint.BigInt::from_uint64(width),
    r.prior_ticks + width,
  )
}

///|
/// Query [start, stop) using two binary searches without building segments.
/// The result is the same as covering the interval and integrating the
/// snapshot's values with the same lifetime.
pub fn Meter::integrate(
  self : Meter,
  start : Int64,
  stop : Int64,
) -> Result[Integral, InvalidInterval] {
  if start > stop {
    return Err({ start, stop, })
  }
  if start == stop {
    return Ok({ weighted_sum: 0N, covered: 0UL, missing: 0UL, })
  }
  let (start_sum, start_ticks) = self.prefix(start)
  let (stop_sum, stop_ticks) = self.prefix(stop)
  let covered = stop_ticks - start_ticks
  Ok({
    weighted_sum: stop_sum - start_sum,
    covered,
    missing: span(start, stop) - covered,
  })
}
