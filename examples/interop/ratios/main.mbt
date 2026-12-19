///|
/// Emit two-step signals for an external rational-arithmetic check.
fn main {
  let mut state = 15803UL
  let draw = fn() {
    state = state * 6364136223846793005UL + 1442695040888963407UL
    state.reinterpret_as_int64()
  }
  for i in 0..<8192 {
    let times = [draw(), draw(), draw()]
    times.sort()
    let start = if i % 4 == 0 { @int64.MIN_VALUE } else { times[0] }
    let cut = times[1]
    let stop = if i % 4 == 0 { @int64.MAX_VALUE } else { times[2] }
    let a = draw()
    let b = draw()
    let (x, y) = match i % 8 {
      0 => (@int64.MIN_VALUE, @int64.MAX_VALUE)
      1 => (a, a)
      2 => (a % 3, b % 3)
      3 => (0L, b)
      4 => (1L, -1L)
      5 => (a >> 40, b >> 20)
      _ => (a, b)
    }
    let source = @tickjoin.Index::new([
      @tickjoin.tick("", start),
      @tickjoin.tick("", cut),
    ])
    let number = fn(row : Int32) { Some(if row == 0 { x } else { y }) }
    let by_parts = source.cover("", start, stop).unwrap().integrate(number)
    let cached = source.meter("", number).integrate(start, stop).unwrap()
    guard cached == by_parts else { abort("inconsistent integrals") }
    let bits = cached.mean().unwrap().reinterpret_as_uint64()
    println(
      "\{start} \{cut} \{stop} \{x} \{y} \{cached.weighted_sum} \{cached.covered} \{bits}",
    )
  }
}
