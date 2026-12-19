///|
/// Resolve fields once, even for an empty table. Integer clocks use a unit
/// agreed by the caller. Arrow timestamps must have matching metadata.
priv struct Fields {
  key : Int32
  time : Int32
  clock : @arrow.DataType
}

///|
fn fields(
  schema : @arrow.Schema,
  key : String,
  time : String,
) -> Fields raise @arrow.ArrowError {
  let seen : Map[String, Bool] = Map([])
  for field in schema.fields {
    if seen.contains(field.name) {
      raise @arrow.Invalid("duplicate field: " + field.name)
    }
    seen[field.name] = true
  }
  let k = schema.field_index(key)
  let t = schema.field_index(time)
  match schema.fields[k].data_type {
    Utf8 | LargeUtf8 => ()
    _ => raise @arrow.Invalid("expected a string column for " + key)
  }
  let clock = schema.fields[t].data_type
  match clock {
    Int64 | Timestamp(_, _) => ()
    _ =>
      raise @arrow.Invalid("expected an int64 or timestamp column for " + time)
  }
  { key: k, time: t, clock, }
}

///|
fn ticks(
  batch : @arrow.RecordBatch,
  fields : Fields,
  source : String,
  offset : Int32,
) -> Array[@tickjoin.Tick] raise @arrow.ArrowError {
  let keys = match batch.columns[fields.key] {
    Strings(a) | LargeStrings(a) => a
    _ => raise @arrow.Invalid("unexpected key column in " + source)
  }
  let times = match batch.columns[fields.time] {
    Int64s(a) | Timestamps(a, _, _) => a
    _ => raise @arrow.Invalid("unexpected time column in " + source)
  }
  let items = []
  for i in 0..<batch.num_rows {
    guard keys[i] is Some(key) else {
      raise @arrow.Invalid("\{source} row \{offset + i} has a null key")
    }
    guard times[i] is Some(time) else {
      raise @arrow.Invalid("\{source} row \{offset + i} has a null time")
    }
    items.push(@tickjoin.tick(key, time))
  }
  items
}

///|
fn label(
  event : @tickjoin.Tick,
  decision : Result[@tickjoin.Hit, @tickjoin.Miss],
) -> String {
  match decision {
    Ok(h) if h.time < event.time => "earlier"
    Ok(h) if h.time > event.time => "later"
    Ok(_) => "same"
    Err(UnknownKey) => "unknown_key"
    Err(NoCandidate) => "no_candidate"
    Err(ExactExcluded) => "exact_excluded"
    Err(TooFar(_)) => "too_far"
  }
}

///|
/// Append nullable source row, source time and exact distance to every
/// event batch. Row numbers span the entire sample table. The optional
/// tj_status column describes each decision, including missing matches.
pub fn annotate(
  events : @arrow.Table,
  samples : @arrow.Table,
  event_key~ : String = "key",
  event_time~ : String = "time",
  sample_key~ : String = "key",
  sample_time~ : String = "time",
  policy~ : @tickjoin.Policy = @tickjoin.policy(),
  status~ : Bool = false,
) -> @arrow.Table raise @arrow.ArrowError {
  let left = fields(events.schema, event_key, event_time)
  let right = fields(samples.schema, sample_key, sample_time)
  if left.clock != right.clock {
    raise @arrow.Invalid(
      "event and sample clocks must have identical types, units and time zones",
    )
  }
  let output = events.schema.fields.copy()
  for field in output {
    if field.name == "tj_row" ||
      field.name == "tj_time" ||
      field.name == "tj_gap" ||
      (status && field.name == "tj_status") {
      raise @arrow.Invalid("output field already exists: " + field.name)
    }
  }
  output.push(@arrow.Field::new("tj_row", Int32))
  output.push(@arrow.Field::new("tj_time", right.clock))
  output.push(@arrow.Field::new("tj_gap", UInt64))
  if status {
    output.push(@arrow.Field::new("tj_status", Utf8, nullable=false))
  }
  let schema = @arrow.Schema::new(output, metadata=events.schema.metadata)
  let observations = []
  for i in 0..<samples.num_batches() {
    let block = samples.get_batch(i)
    observations.append(ticks(block, right, "sample", observations.length()))
  }
  let index = @tickjoin.Index::new(observations)
  let batches = []
  let mut offset = 0
  for i in 0..<events.num_batches() {
    let batch = events.get_batch(i)
    let requests = ticks(batch, left, "event", offset)
    let rows = []
    let times = []
    let gaps = []
    let labels = []
    for event in requests {
      let hit = if status {
        let decision = index.explain(event, policy~).result
        labels.push(Some(label(event, decision)))
        match decision {
          Ok(h) => Some(h)
          Err(_) => None
        }
      } else {
        index.lookup(event, policy~)
      }
      rows.push(hit.map(h => h.row))
      times.push(hit.map(h => h.time))
      gaps.push(hit.map(h => h.distance))
    }
    let columns = batch.columns.copy()
    columns.push(@arrow.Int32s(rows))
    match right.clock {
      Timestamp(unit, zone) =>
        columns.push(@arrow.Timestamps(times, unit, zone))
      _ => columns.push(@arrow.Int64s(times))
    }
    columns.push(@arrow.UInt64s(gaps))
    if status {
      columns.push(@arrow.Strings(labels))
    }
    batches.push(@arrow.RecordBatch::new(schema, columns))
    offset += batch.num_rows
  }
  @arrow.Table::new(schema, batches)
}
