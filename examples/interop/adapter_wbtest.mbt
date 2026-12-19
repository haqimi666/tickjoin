///|
fn two_columns(
  key : @arrow.Column,
  time : @arrow.Column,
  key_name~ : String = "key",
  time_name~ : String = "time",
) -> @arrow.Table raise @arrow.ArrowError {
  let schema = @arrow.Schema::new([
    @arrow.Field::new(key_name, key.data_type()),
    @arrow.Field::new(time_name, time.data_type()),
  ])
  @arrow.Table::new(schema, [@arrow.RecordBatch::new(schema, [key, time])])
}

///|
test "select across file batches, retaining zero-based sample IDs and event order" {
  let events = two_columns(
    LargeStrings([Some("B"), Some("A"), Some("C"), Some("A")]),
    Int64s([Some(7), Some(5), Some(6), Some(4)]),
    key_name="service",
    time_name="request",
  ).rechunk(2)
  let samples = two_columns(
    Strings([Some("A"), Some("B"), Some("A"), Some("A")]),
    Int64s([Some(5), Some(7), Some(3), Some(5)]),
  ).rechunk(2)
  let source = @arrow.Table::from_file(samples.to_file())
  let result = annotate(
    events,
    source,
    event_key="service",
    event_time="request",
  )
  let restored = @arrow.Table::from_stream(result.to_stream())
  assert_eq(restored.num_batches(), 2)
  assert_eq(restored.num_rows(), 4)
  assert_eq(restored.schema.fields.map(f => f.name), [
    "service", "request", "tj_row", "tj_time", "tj_gap",
  ])
  let first = restored.get_batch(0)
  let second = restored.get_batch(1)
  guard first.columns[2] is Int32s(ids) else { fail("wrong row ID type") }
  assert_eq(ids, [Some(1), Some(3)])
  guard second.columns[2] is Int32s(ids) else { fail("wrong row ID type") }
  assert_eq(ids, [None, Some(2)])
  guard second.columns[4] is UInt64s(gaps) else { fail("wrong distance type") }
  assert_eq(gaps, [None, Some(1UL)])
  assert_eq(events.schema.fields.length(), 2)
  assert_eq(samples.schema.fields.length(), 2)
}

///|
test "timestamp units and zones are part of the contract" {
  let t = 1700000000000000000L
  let zone = Some("UTC")
  let event = two_columns(
    Strings([Some("X")]),
    Timestamps([Some(t)], Nanosecond, zone),
  )
  let history = two_columns(
    Strings([Some("X"), Some("X")]),
    Timestamps([Some(t - 1), Some(t + 1)], Nanosecond, zone),
  )
  let result = annotate(
    event,
    history,
    policy=@tickjoin.policy(direction=Nearest, tie=Later),
  )
  assert_eq(
    result.schema.fields[3].data_type,
    @arrow.Timestamp(Nanosecond, zone),
  )
  guard result.get_batch(0).columns[3] is Timestamps(times, _, _) else {
    fail("lost timestamp")
  }
  assert_eq(times, [Some(t + 1)])
  for
    column in [
      @arrow.Int64s([Some(t)]),
      Timestamps([Some(t)], Second, zone),
      Timestamps([Some(t)], Nanosecond, None),
    ] {
    let bad = two_columns(Strings([Some("X")]), column)
    assert_true((Ok(annotate(event, bad)) catch { e => Err(e) }) is Err(_))
  }
}

///|
test "empty tables still validate schemas and reserve output names" {
  let empty = @arrow.Table::new(
    @arrow.Schema::new([
      @arrow.Field::new("key", Utf8),
      @arrow.Field::new("time", Int64),
    ]),
    [],
  )
  let data = two_columns(Strings([Some("A")]), Int64s([Some(5)]))
  let result = annotate(data, empty)
  assert_true(result.get_row(0)[2] is None)
  let no_events = annotate(empty, data)
  assert_eq(no_events.num_rows(), 0)
  assert_eq(no_events.schema.fields.length(), 5)
  assert_true((Ok(annotate(result, data)) catch { e => Err(e) }) is Err(_))
  assert_true(
    (Ok(annotate(empty, empty, sample_time="missing")) catch { e => Err(e) })
    is Err(_),
  )
  let invalid = two_columns(Strings([None]), Int64s([Some(2)]))
  assert_true(
    (Ok(annotate(invalid, data)) catch { e => Err(e) })
    is Err(@arrow.Invalid("event row 0 has a null key")),
  )
  let numeric = two_columns(Int32s([Some(1)]), Int64s([Some(2)]))
  assert_true((Ok(annotate(numeric, data)) catch { e => Err(e) }) is Err(_))
  let short = two_columns(Strings([Some("A")]), Int32s([Some(2)]))
  assert_true((Ok(annotate(data, short)) catch { e => Err(e) }) is Err(_))
}

///|
test "status separates unavailable data from rejected candidates" {
  let events = two_columns(
    Strings([Some("x"), Some("x"), Some("x"), Some("x"), Some("y")]),
    Int64s([Some(4), Some(5), Some(6), Some(9), Some(5)]),
  )
  let data = two_columns(Strings([Some("x")]), Int64s([Some(5)]))
  let strict = @tickjoin.policy(allow_exact=false, tolerance=1)
  let out = annotate(events, data, policy=strict, status=true).get_batch(0)
  guard out.columns[2] is Int32s(ids) else { fail("row type") }
  assert_eq(ids, [None, None, Some(0), None, None])
  guard out.columns[5] is Strings(labels) else { fail("status type") }
  assert_eq(labels, [
    Some("no_candidate"),
    Some("exact_excluded"),
    Some("earlier"),
    Some("too_far"),
    Some("unknown_key"),
  ])
  let nearest = annotate(
    events,
    data,
    policy=@tickjoin.policy(direction=Nearest),
    status=true,
  ).get_batch(0)
  guard nearest.columns[5] is Strings(labels) else { fail("status type") }
  assert_eq(labels, [
    Some("later"),
    Some("same"),
    Some("earlier"),
    Some("earlier"),
    Some("unknown_key"),
  ])
  let with_label = events
    .get_batch(0)
    .insert_column(
      2,
      @arrow.Field::new("tj_status", Utf8),
      Strings(Array::make(5, None)),
    )
  let labeled = @arrow.Table::new(with_label.schema, [with_label])
  assert_eq(annotate(labeled, data).num_rows(), 5)
  assert_true(
    (Ok(annotate(labeled, data, status=true)) catch { e => Err(e) }) is Err(_),
  )
}

///|
test "reject ambiguous payload names on either input, keep empty string keys" {
  let data = two_columns(Strings([Some("")]), Int64s([Some(1)]))
  let schema = @arrow.Schema::new([
    @arrow.Field::new("key", Utf8),
    @arrow.Field::new("time", Int64),
    @arrow.Field::new("a", Int64),
    @arrow.Field::new("a", Int64),
  ])
  let duplicate = @arrow.Table::new(schema, [])
  assert_true(
    (Ok(annotate(data, duplicate)) catch { e => Err(e) })
    is Err(@arrow.Invalid("duplicate field: a")),
  )
  assert_true(
    (Ok(annotate(duplicate, data)) catch { e => Err(e) })
    is Err(@arrow.Invalid("duplicate field: a")),
  )
  guard annotate(data, data).get_batch(0).columns[2] is Int32s(ids) else {
    fail("row type")
  }
  assert_eq(ids, [Some(0)])
}
