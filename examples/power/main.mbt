///|
/// Milliseconds and watts. Row 3 updates the reading for A at 105 ms.
fn main {
  let samples = [
    @tickjoin.tick("A", 105),
    @tickjoin.tick("B", 103),
    @tickjoin.tick("A", 100),
    @tickjoin.tick("A", 105),
    @tickjoin.tick("A", 109),
  ]
  let watts = [80L, 210L, 60L, 86L, 70L]
  let tasks = [
    @tickjoin.tick("A", 104),
    @tickjoin.tick("A", 105),
    @tickjoin.tick("B", 104),
    @tickjoin.tick("A", 114),
  ]
  let readings = @tickjoin.asof(
    tasks,
    samples,
    policy=@tickjoin.policy(tolerance=4),
  )
  for i, task in tasks {
    let source = "\{task.key} at \{task.time} ms"
    match readings[i] {
      Some(hit) =>
        println(
          "\{source} -> row \{hit.row}, \{watts[hit.row]} W, age \{hit.distance} ms",
        )
      None => println("\{source} -> no reading within 4 ms")
    }
  }
  let plan = @tickjoin.Index::new(samples)
    .cover("A", 100, 113, hold_for=4)
    .unwrap()
  for part in plan.segments() {
    if part.sample is None {
      println("A gap [\{part.start}, \{part.stop}) ms")
    }
  }
  let power = plan.integrate(row => Some(watts[row]))
  if power.mean() is Some(mean) {
    println(
      "A [100, 113) ms -> \{power.weighted_sum} W*ms over \{power.covered} ms, mean \{mean} W",
    )
  }
}
