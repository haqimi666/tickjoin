///|
/// Replay unordered event and sensor packets. A block contains three events
/// for a measured channel and one event for an unobserved channel.
fn main {
  let s = @tickjoin.Stream::new(
    direction=Nearest,
    tie=Later,
    tolerance=1,
    max_stamps=3,
    max_pending=5,
  )
  let payloads : Map[Int32, String] = Map([])
  let released = []
  let mut peak = 0
  let mut emitted = 0
  let mut missing = 0
  let mut dropped = 0
  let consume = fn(rows : Array[@tickjoin.Emission]) {
    for r in rows {
      let value = match r.hit {
        Some(h) => payloads[h.row]
        None => {
          missing += 1
          "no reading"
        }
      }
      if emitted < 4 {
        println("event \{r.event_row} at \{r.event.time} -> \{value}")
      }
      emitted += 1
    }
    // Some of these rows were used for the last time in this very batch.
    for row in released {
      payloads.remove(row)
      dropped += 1
    }
    released.clear()
    peak = peak.max(payloads.length())
  }
  for block in 0..<4096 {
    let start = (3 * block).to_int64()
    for (name, offset) in [("p", 2L), ("p", 0L), ("p", 1L), ("q", 1L)] {
      ignore(s.push(Events, @tickjoin.tick(name, start + offset)).unwrap())
    }
    // The three packets at start + 2 have distinct arrival positions.
    for offset in [2L, 0L, 2L, 2L] {
      let item = @tickjoin.tick("p", start + offset)
      let row = s.push(Samples, item, released~).unwrap()
      payloads[row] = "packet " + row.to_string()
      consume([])
    }
    consume(s.advance(Events, start + 2, released~).unwrap())
    consume(s.advance(Samples, start + 2, released~).unwrap())
  }
  consume(s.finish(released~))
  guard dropped == s.progress().accepted_samples && payloads.is_empty() else {
    abort("unreleased packets")
  }
  println("\{emitted} events, \{missing} missing, \{dropped} packets released")
  println("peak after draining: \{peak} packets, final: \{payloads.length()}")
}
