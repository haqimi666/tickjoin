///|
/// Reversed bounds do not describe a time interval.
#derive(Eq, Debug)
pub struct InvalidInterval {
  start : Int64
  stop : Int64
}

///|
/// One half-open span. The sample age is measured at the start of the span.
/// None marks a gap, including time before the first observation.
#derive(Eq, Debug)
pub struct Segment {
  start : Int64
  stop : Int64
  sample : Hit?
}

///|
/// Non-overlapping segments partitioning the entire requested interval.
pub struct Coverage {
  covered : UInt64
  missing : UInt64
  priv parts : Array[Segment]
}

///|
/// Access a copy so changes to the returned array cannot alter the totals.
pub fn Coverage::segments(self : Coverage) -> Array[Segment] {
  self.parts.copy()
}

///|
/// Integrate integer readings in units of value times ticks. Only the
/// mean converts to floating point. Missing values add no covered time.
#derive(Eq, Debug)
pub struct Integral {
  weighted_sum : BigInt
  covered : UInt64
  missing : UInt64
}

///|
/// Time-weighted mean over intervals with a known value. Round the exact
/// ratio once to the nearest Double, choosing an even significand on ties.
pub fn Integral::mean(self : Integral) -> Double? {
  if self.covered == 0UL {
    return None
  }
  if self.weighted_sum == 0N {
    return Some(0.0)
  }
  let n = self.weighted_sum.abs()
  let d = @bigint.BigInt::from_uint64(self.covered)
  // A nonzero average of Int64 readings over at most 2^64-1 ticks has
  // magnitude between 2^-64 and 2^63. Its binary64 result is normal.
  let guess = n.bit_length() - d.bit_length()
  let below = if guess >= 0 { n < d << guess } else { n << -guess < d }
  let e = if below { guess - 1 } else { guess }
  let num = n << (52 - e).max(0)
  let den = d << (e - 52).max(0)
  let q = num / den
  let twice = (num - q * den) << 1
  let up = twice > den || (twice == den && (q & 1N) == 1N)
  let significand = q.to_uint64() + (if up { 1UL } else { 0UL })
  // The leading bit contributes one exponent unit. Addition also handles
  // the carry when rounding a value just below a power of two.
  let bits = ((e + 1022).to_int64().reinterpret_as_uint64() << 52) + significand
  let magnitude = bits.reinterpret_as_double()
  Some(if self.weighted_sum < 0N { -magnitude } else { magnitude })
}

///|
/// Look up a value by original sample row. Returning None marks the entire
/// segment missing, without carrying an older observation through it.
pub fn Coverage::integrate(
  self : Coverage,
  value : (Int32) -> Int64?,
) -> Integral {
  let mut sum = 0N
  let mut missing = self.missing
  for part in self.parts {
    guard part.sample is Some(h) else { continue }
    let width = span(part.start, part.stop)
    match value(h.row) {
      None => missing += width
      Some(v) =>
        sum = sum +
          @bigint.BigInt::from_int64(v) * @bigint.BigInt::from_uint64(width)
    }
  }
  {
    weighted_sum: sum,
    covered: self.covered + self.missing - missing,
    missing,
  }
}

///|
/// Clip the lifetime without ever adding a duration to a signed time.
fn expiry(time : Int64, cut : Int64, hold_for : UInt64?) -> Int64 {
  guard hold_for is Some(limit) && limit < span(time, cut) else { return cut }
  ((ordinal(time) + limit) ^ 0x8000000000000000UL).reinterpret_as_int64()
}

///|
/// Partition [start, stop) by the latest sample for the key. A reading at t
/// holds until the next reading or t + hold_for, whichever comes first.
/// An omitted lifetime lasts until replacement. Zero covers no time.
pub fn Index::cover(
  self : Index,
  key : String,
  start : Int64,
  stop : Int64,
  hold_for? : UInt64,
) -> Result[Coverage, InvalidInterval] {
  if start > stop {
    return Err({ start, stop, })
  }
  let parts : Array[Segment] = []
  let whole = span(start, stop)
  if start == stop {
    return Ok({ covered: 0, missing: 0, parts, })
  }
  guard self.groups.get(key) is Some(group) && hold_for != Some(0UL) else {
    parts.push({ start, stop, sample: None, })
    return Ok({ covered: 0, missing: whole, parts, })
  }
  let mut i = match group.binary_search_by(s => s.time.compare(start)) {
    Ok(i) => i
    Err(i) => i - 1
  }
  let mut cursor = start
  if i < 0 {
    cursor = group[0].time.min(stop)
    parts.push({ start, stop: cursor, sample: None, })
    i = 0
  }
  let mut covered = 0UL
  while cursor < stop {
    let point = group[i]
    i += 1
    let cut = if i < group.length() { group[i].time.min(stop) } else { stop }
    let valid_to = expiry(point.time, cut, hold_for)
    if cursor < valid_to {
      let hit : Hit = {
        row: point.last,
        time: point.time,
        distance: span(point.time, cursor),
      }
      parts.push({ start: cursor, stop: valid_to, sample: Some(hit), })
      covered += span(cursor, valid_to)
      cursor = valid_to
    }
    if cursor < cut {
      parts.push({ start: cursor, stop: cut, sample: None, })
    }
    cursor = cut
  }
  Ok({ covered, missing: whole - covered, parts, })
}
