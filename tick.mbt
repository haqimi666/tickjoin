///|
/// A group key and an event time. All inputs use the same clock and unit.
#derive(Eq, Debug)
pub(all) struct Tick {
  key : String
  time : Int64
}

///|
/// Construct a tick without copying the associated payload.
pub fn tick(key : String, time : Int64) -> Tick {
  { key, time, }
}

///|
/// Backward selects the most recent observation. Forward selects the next.
/// Nearest compares both sides, regardless of whether data is causal.
#derive(Eq, Debug)
pub(all) enum Direction {
  Backward
  Forward
  Nearest
}

///|
/// Preference for different sample times at the same distance.
#derive(Eq, Debug)
pub(all) enum Tie {
  Earlier
  Later
}

///|
/// The time limit is inclusive. An omitted limit allows any distance.
#derive(Eq, Debug)
pub struct Policy {
  direction : Direction
  tolerance : UInt64?
  allow_exact : Bool
  tie : Tie
}

///|
/// Defaults to the last sample at or before the query. With allow_exact=false
/// all observations at the query time are excluded, including duplicates.
pub fn policy(
  direction~ : Direction = Backward,
  tolerance? : UInt64,
  allow_exact~ : Bool = true,
  tie~ : Tie = Earlier,
) -> Policy {
  { direction, tolerance, allow_exact, tie, }
}

///|
/// Position in the original sample sequence, its timestamp and the exact gap.
#derive(Eq, Debug)
pub struct Hit {
  row : Int32
  time : Int64
  distance : UInt64
}

///|
/// Flipping the sign bit maps the signed time axis to [0, 2^64 - 1]
/// in ascending order. Subtract only after ordering the operands.
fn ordinal(time : Int64) -> UInt64 {
  time.reinterpret_as_uint64() ^ 0x8000000000000000UL
}

///|
fn span(lo : Int64, hi : Int64) -> UInt64 {
  ordinal(hi) - ordinal(lo)
}

///|
/// The only two rows at an instant which can ever be selected.
priv struct Stamp {
  time : Int64
  first : Int32
  last : Int32
}

///|
fn choose(
  query : Int64,
  past : Stamp?,
  future : Stamp?,
  options : Policy,
) -> Hit? {
  let left = past.map(p => Hit::{
    row: p.last,
    time: p.time,
    distance: span(p.time, query),
  })
  let right = future.map(f => Hit::{
    row: f.first,
    time: f.time,
    distance: span(query, f.time),
  })
  select_hit(left, right, options)
}

///|
/// A tie at distance zero is the same timestamp. Keep its last arrival.
fn select_hit(past : Hit?, future : Hit?, options : Policy) -> Hit? {
  let selected = match (past, future) {
    (None, None) => return None
    (Some(p), None) => p
    (None, Some(f)) => f
    (Some(p), Some(f)) =>
      if p.distance < f.distance ||
        (
          p.distance == f.distance &&
          (p.distance == 0UL || options.tie == Earlier)
        ) {
        p
      } else {
        f
      }
  }
  if options.tolerance is Some(limit) && selected.distance > limit {
    None
  } else {
    Some(selected)
  }
}
