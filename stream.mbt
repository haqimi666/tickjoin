///|
/// A final result. Event and sample row numbers count successful pushes
/// independently, starting at zero.
#derive(Eq, Debug)
pub struct Emission {
  event_row : Int32
  event : Tick
  hit : Hit?
}

///|
/// A rejected operation leaves the stream unchanged, including row counters.
#derive(Eq, Debug)
pub(all) enum StreamError {
  Closed
  Late(Input, time~ : Int64, through~ : Int64)
  Regression(Input, previous~ : Int64, through~ : Int64)
  Capacity(Input)
  RowLimit(Input)
}

///|
/// Instantaneous counts and inclusive watermarks. A retained stamp is one
/// (key, time) pair even if that time has multiple observations.
#derive(Eq, Debug)
pub struct Progress {
  accepted_events : Int32
  accepted_samples : Int32
  pending_events : Int32
  retained_stamps : Int32
  retained_rows : Int32
  events_through : Int64?
  samples_through : Int64?
  closed : Bool
}

///|
/// Two independently advancing inputs on the same time axis. The queue
/// stores events by (time, arrival), and each key has an ordered timeline.
/// A second, global time index lets eviction skip unaffected keys.
pub struct Stream {
  policy : Policy
  max_pending : UInt32?
  max_stamps : UInt32?
  priv pending : @sorted_map.SortedMap[Int64, Array[(Int32, String)]]
  priv groups : Map[String, @sorted_map.SortedMap[Int64, Stamp]]
  priv by_time : @sorted_map.SortedMap[Int64, Array[String]]
  priv mut next_event : Int32
  priv mut next_sample : Int32
  priv mut waiting : Int32
  priv mut retained : Int32
  priv mut live_rows : Int32
  priv mut events_through : Int64?
  priv mut samples_through : Int64?
  priv mut closed : Bool
}

///|
/// Require a finite lookaround distance. Limits cap queued events and distinct
/// sample stamps, respectively. Omit a limit to allow growth up to RowLimit.
pub fn Stream::new(
  tolerance~ : UInt64,
  direction~ : Direction = Backward,
  allow_exact~ : Bool = true,
  tie~ : Tie = Earlier,
  max_pending? : UInt32,
  max_stamps? : UInt32,
) -> Stream {
  {
    policy: policy(direction~, tolerance~, allow_exact~, tie~),
    max_pending,
    max_stamps,
    pending: @sorted_map.SortedMap([]),
    groups: Map([]),
    by_time: @sorted_map.SortedMap([]),
    next_event: 0,
    next_sample: 0,
    waiting: 0,
    retained: 0,
    live_rows: 0,
    events_through: None,
    samples_through: None,
    closed: false,
  }
}

///|
pub fn Stream::progress(self : Stream) -> Progress {
  {
    accepted_events: self.next_event,
    accepted_samples: self.next_sample,
    pending_events: self.waiting,
    retained_stamps: self.retained,
    retained_rows: self.live_rows,
    events_through: self.events_through,
    samples_through: self.samples_through,
    closed: self.closed,
  }
}

///|
fn Stream::watermark(self : Stream, input : Input) -> Int64? {
  match input {
    Events => self.events_through
    Samples => self.samples_through
  }
}

///|
/// Bound both queued and still admissible events. When the event input
/// ends, only the pending queue can consume observations.
fn Stream::event_range(self : Stream) -> (Int64, Int64)? {
  guard self.events_through is Some(t) else {
    return Some((@int64.MIN_VALUE, @int64.MAX_VALUE))
  }
  if t == @int64.MAX_VALUE {
    guard self.pending.first() is Some((first, _)) else { return None }
    return Some((first, self.pending.last().unwrap().0))
  }
  let first = match self.pending.first() {
    Some((time, _)) if time <= t => time
    _ => t + 1
  }
  Some((first, @int64.MAX_VALUE))
}

///|
/// Can a sample serve any instant in this inclusive event range? Inside
/// the range a strict match needs a valid adjacent tick on the right side
/// for Backward, or on the left side for Forward.
fn obsolete(time : Int64, bounds : (Int64, Int64)?, options : Policy) -> Bool {
  guard bounds is Some((first, last)) else { return true }
  let limit = options.tolerance.unwrap()
  if time < first {
    return options.direction == Forward || span(time, first) > limit
  }
  if time > last {
    return options.direction == Backward || span(last, time) > limit
  }
  if options.allow_exact {
    return false
  }
  if limit == 0UL {
    return true
  }
  match options.direction {
    Forward => time == first
    Backward => time == last
    Nearest => first == last
  }
}

///|
fn report_release(output : Array[Int32]?, row : Int32) -> Unit {
  if output is Some(ids) {
    ids.push(row)
  }
}

///|
/// A fixed direction can use at most one end of a duplicate run.
/// Nearest may use either end depending on the event time.
fn Stream::replace_stamp(
  self : Stream,
  old : Stamp,
  row : Int32,
  released : Array[Int32]?,
) -> Stamp {
  match self.policy.direction {
    Backward => {
      report_release(released, old.last)
      { time: old.time, first: row, last: row, }
    }
    Forward => {
      report_release(released, row)
      old
    }
    Nearest => {
      if old.first == old.last {
        self.live_rows += 1
      } else {
        report_release(released, old.last)
      }
      { ..old, last: row, }
    }
  }
}

///|
/// Accept an event or sample and return its original row. Data for an
/// input at or before its own watermark is late, even at the boundary.
/// Pass released to collect sample rows that future results cannot use.
/// Even the newly accepted row can be released immediately, for example
/// a superseded duplicate or a reading older than every possible window.
pub fn Stream::push(
  self : Stream,
  input : Input,
  item : Tick,
  released? : Array[Int32],
) -> Result[Int32, StreamError] {
  if self.closed {
    return Err(Closed)
  }
  let time = item.time
  if self.watermark(input) is Some(through) && time <= through {
    return Err(Late(input, time~, through~))
  }
  match input {
    Events => {
      let row = self.next_event
      if row == @int.MAX_VALUE {
        return Err(RowLimit(Events))
      }
      if self.max_pending is Some(n) && self.waiting.reinterpret_as_uint() >= n {
        return Err(Capacity(Events))
      }
      self.pending.get_or_init(time, () => []).push((row, item.key))
      self.waiting += 1
      self.next_event += 1
      Ok(row)
    }
    Samples => {
      let row = self.next_sample
      if row == @int.MAX_VALUE {
        return Err(RowLimit(Samples))
      }
      if obsolete(time, self.event_range(), self.policy) {
        report_release(released, row)
      } else {
        let key = item.key
        if self.groups.get(key) is Some(group) && group.get(time) is Some(old) {
          group[time] = self.replace_stamp(old, row, released)
        } else {
          if self.max_stamps is Some(n) &&
            self.retained.reinterpret_as_uint() >= n {
            return Err(Capacity(Samples))
          }
          let group = self.groups.get_or_init(key, () => {
            @sorted_map.SortedMap([])
          })
          group[time] = { time, first: row, last: row, }
          self.by_time.get_or_init(time, () => []).push(key)
          self.retained += 1
          self.live_rows += 1
        }
      }
      self.next_sample += 1
      Ok(row)
    }
  }
}

///|
fn Stream::match_event(self : Stream, event : Tick) -> Hit? {
  guard self.groups.get(event.key) is Some(group) else { return None }
  let time = event.time
  let past = if self.policy.direction == Forward {
    None
  } else if self.policy.allow_exact {
    group.last_le(time)
  } else {
    group.last_lt(time)
  }
  let future = if self.policy.direction == Backward {
    None
  } else if self.policy.allow_exact {
    group.first_ge(time)
  } else {
    group.first_gt(time)
  }
  choose(time, past.map(p => p.1), future.map(p => p.1), self.policy)
}

///|
fn Stream::discard_time(
  self : Stream,
  time : Int64,
  keys : Array[String],
  released : Array[Int32]?,
) -> Unit {
  self.by_time.remove(time)
  for key in keys {
    let group = self.groups[key]
    let stamp = group[time]
    report_release(released, stamp.first)
    self.live_rows -= 1
    if stamp.last != stamp.first {
      report_release(released, stamp.last)
      self.live_rows -= 1
    }
    group.remove(time)
    if group.is_empty() {
      self.groups.remove(key)
    }
    self.retained -= 1
  }
}

///|
fn Stream::reclaim(self : Stream, released : Array[Int32]?) -> Unit {
  let bounds = self.event_range()
  while self.by_time.first() is Some((time, keys)) &&
        obsolete(time, bounds, self.policy) {
    self.discard_time(time, keys, released)
  }
  while self.by_time.last() is Some((time, keys)) &&
        obsolete(time, bounds, self.policy) {
    self.discard_time(time, keys, released)
  }
  // With one possible event time, strict nearest can leave an interior
  // hole surrounded by two useful samples.
  if bounds is Some((first, last)) &&
    first == last &&
    !self.policy.allow_exact &&
    self.by_time.get(first) is Some(keys) {
    self.discard_time(first, keys, released)
  }
}

///|
/// Use differences to avoid rolling over the time axis at t + tolerance.
fn Stream::ready(self : Stream, time : Int64) -> Bool {
  guard self.events_through is Some(left) &&
    self.samples_through is Some(right) &&
    time <= left &&
    time <= right else {
    return false
  }
  self.policy.direction == Backward ||
  right == @int64.MAX_VALUE ||
  span(time, right) >= self.policy.tolerance.unwrap()
}

///|
fn Stream::drain(self : Stream, released : Array[Int32]?) -> Array[Emission] {
  let out = []
  while self.pending.first() is Some((time, events)) && self.ready(time) {
    ignore(self.pending.pop_first())
    for (row, key) in events {
      let event = tick(key, time)
      out.push(Emission::{
        event_row: row,
        event,
        hit: self.match_event(event),
      })
    }
    self.waiting -= events.length()
  }
  self.reclaim(released)
  out
}

///|
/// Promise that this input has no more records at or before through.
/// Return newly final events in time order, then in arrival order for ties.
/// Consume these events before dropping any payloads appended to released.
pub fn Stream::advance(
  self : Stream,
  input : Input,
  through : Int64,
  released? : Array[Int32],
) -> Result[Array[Emission], StreamError] {
  if self.closed {
    return Err(Closed)
  }
  if self.watermark(input) is Some(previous) && through < previous {
    return Err(Regression(input, previous~, through~))
  }
  match input {
    Events => self.events_through = Some(through)
    Samples => self.samples_through = Some(through)
  }
  Ok(self.drain(released))
}

///|
/// End both inputs and return all outstanding results exactly once.
/// After consuming the output, every remaining sample row may be dropped.
pub fn Stream::finish(
  self : Stream,
  released? : Array[Int32],
) -> Array[Emission] {
  if self.closed {
    return []
  }
  self.closed = true
  self.events_through = Some(@int64.MAX_VALUE)
  self.samples_through = Some(@int64.MAX_VALUE)
  self.drain(released)
}
