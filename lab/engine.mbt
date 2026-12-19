///|
/// Decimal strings preserve the complete signed or unsigned clock across
/// the JavaScript boundary. Display labels stay with the host.
#derive(FromJson)
priv struct Event {
  key : String
  time : String
}

///|
#derive(FromJson)
priv struct Sample {
  key : String
  time : String
  value : Json
}

///|
#derive(FromJson)
priv struct Request {
  events : Array[Event]
  samples : Array[Sample]
  selected : Json
  start : String
  stop : String
  direction : String
  tolerance : String
  hold : String
  allow_exact : Bool
  later : Bool
}

///|
#derive(ToJson)
priv struct Source {
  row : Int32
  time : String
  distance : String
}

///|
#derive(ToJson)
priv struct Decision {
  status : String
  hit : Source?
  rejected : Source?
}

///|
#derive(ToJson)
priv struct Evidence {
  before : Source?
  after : Source?
  first : Int32?
  last : Int32?
}

///|
#derive(ToJson)
priv struct Part {
  start : String
  stop : String
  row : Int32?
}

///|
#derive(ToJson)
priv struct Window {
  known : String
  missing : String
  sum : String
  mean : String?
  parts : Array[Part]
}

///|
#derive(ToJson)
priv struct Answer {
  selected : Int32
  decisions : Array[Decision]
  evidence : Evidence
  matched : Int32
  future : Int32
  reachable : Int32
  threshold : String?
  window : Window
}

///|
priv suberror InputError {
  Invalid(String)
}

///|
fn signed(value : String, label : String) -> Int64 raise InputError {
  let digits = if value.has_prefix("-") { value[1:] } else { value[:] }
  if value.length() > 24 {
    raise Invalid(label + "最多填写 24 个字符")
  }
  if digits.is_empty() || !digits.iter().all(c => c >= '0' && c <= '9') {
    raise Invalid(label + "应为十进制整数")
  }
  @string.parse_int64(value, radix=10) catch {
    _ => raise Invalid(label + "超出有符号 64 位范围")
  }
}

///|
fn distance(value : String, label : String) -> UInt64? raise InputError {
  if value == "" {
    return None
  }
  if value.length() > 24 {
    raise Invalid(label + "最多填写 24 个字符")
  }
  if !value.iter().all(c => c >= '0' && c <= '9') {
    raise Invalid(label + "应为非负整数")
  }
  Some(@string.parse_uint64(value, radix=10)) catch {
    _ => raise Invalid(label + "超出无符号 64 位范围")
  }
}

///|
fn source(h : @tickjoin.Hit) -> Source {
  { row: h.row, time: h.time.to_string(), distance: h.distance.to_string(), }
}

///|
fn decision(
  event : @tickjoin.Tick,
  result : Result[@tickjoin.Hit, @tickjoin.Miss],
) -> Decision {
  let (status, hit, rejected) = match result {
    Ok(h) if h.time < event.time => ("earlier", Some(source(h)), None)
    Ok(h) if h.time > event.time => ("later", Some(source(h)), None)
    Ok(h) => ("same", Some(source(h)), None)
    Err(UnknownKey) => ("unknown_key", None, None)
    Err(NoCandidate) => ("no_candidate", None, None)
    Err(ExactExcluded) => ("exact_excluded", None, None)
    Err(TooFar(h)) => ("too_far", None, Some(source(h)))
  }
  { status, hit, rejected, }
}

///|
// Keep an integral mean exact even when it exceeds the precision of Double.
fn mean_text(total : @tickjoin.Integral) -> String? {
  if total.covered == 0UL {
    return None
  }
  let divisor = @bigint.BigInt::from_uint64(total.covered)
  let integer = total.weighted_sum / divisor
  if integer * divisor == total.weighted_sum {
    Some(integer.to_string())
  } else {
    total.mean().map(x => x.to_string())
  }
}

///|
/// Decode the original JSON token once, without a floating-point exponent.
/// For 0.01200e3 the coefficient is 12 and an exponent of 3 leaves no
/// trailing zeros to append. An event index has at most three digits.
fn event_row(value : Json) -> Int32? {
  guard value is Number(_, repr=Some(raw)) else { return None }
  let end = raw.find_by(c => c == 'e' || c == 'E').unwrap_or(raw.length())
  let mantissa = raw[:end].trim_start(chars="-")
  let (units, decimals) = mantissa.split_once(".").unwrap_or((mantissa, ""))
  let digits = (units.to_owned() + decimals.to_owned()).trim_start(chars="0")
  if digits.is_empty() {
    return Some(0)
  }
  let coefficient = digits.trim_end(chars="0")
  if raw.has_prefix("-") || coefficient.length() > 3 {
    return None
  }
  let power = if end == raw.length() {
    0
  } else {
    @string.parse_int(raw[end + 1:].trim_start(chars="+"), radix=10) catch {
      _ => return None
    }
  }
  let shift = decimals.length() - (digits.length() - coefficient.length())
  if power < shift || power > shift + 3 - coefficient.length() {
    return None
  }
  let mut row = @string.parse_int(coefficient, radix=10) catch {
    _ => return None
  }
  for _ in 0..<(power - shift) {
    row *= 10
  }
  Some(row)
}

///|
fn analyze(req : Request) -> Answer raise InputError {
  if req.events.length() > 128 || req.samples.length() > 512 {
    raise Invalid("演示最多接收 128 条事件和 512 条采样")
  }
  guard event_row(req.selected) is Some(selected) else {
    raise Invalid("selected 应为事件原始行号，从 0 开始。")
  }
  if selected >= req.events.length() {
    raise Invalid("请选择已有的事件")
  }
  let start = signed(req.start, "区间起点")
  let stop = signed(req.stop, "区间终点")
  if start >= stop {
    raise Invalid("演示区间的终点必须晚于起点")
  }
  let direction : @tickjoin.Direction = match req.direction {
    "backward" => Backward
    "forward" => Forward
    "nearest" => Nearest
    _ => raise Invalid("未知的匹配方向")
  }
  let tolerance = distance(req.tolerance, "最大时差")
  let hold_for = distance(req.hold, "保持时长")
  let policy = @tickjoin.policy(
    direction~,
    tolerance?,
    allow_exact=req.allow_exact,
    tie=if req.later { Later } else { Earlier },
  )
  let events = []
  for i, e in req.events {
    events.push(@tickjoin.tick(e.key, signed(e.time, "事件 \{i} 的时间")))
  }
  let samples = []
  let values = []
  for i, s in req.samples {
    samples.push(@tickjoin.tick(s.key, signed(s.time, "采样 \{i} 的时间")))
    let value = match s.value {
      String(n) => Some(signed(n, "采样 \{i} 的值"))
      Null => None
      _ => raise Invalid("采样 \{i} 的值应为整数字符串或 null")
    }
    values.push(value)
  }
  let index = @tickjoin.Index::new(samples)
  let decisions = events.map(e => decision(e, index.explain(e, policy~).result))
  let picked = events[selected]
  let detail = index.explain(picked, policy~)
  let evidence : Evidence = {
    before: detail.before.map(source),
    after: detail.after.map(source),
    first: detail.same.map(r => r.first),
    last: detail.same.map(r => r.last),
  }
  let profile = index.profile(events, policy~)
  let counts = profile.counts()
  let all = profile.counts(tolerance=@uint64.MAX_VALUE)
  let reachable = all.matched()
  let threshold = if reachable == 0 {
    None
  } else {
    profile
    .min_tolerance(reachable.reinterpret_as_uint())
    .map(n => n.to_string())
  }
  let plan = index.cover(picked.key, start, stop, hold_for?).unwrap()
  let total = plan.integrate(i => values[i])
  let window : Window = {
    known: total.covered.to_string(),
    missing: total.missing.to_string(),
    sum: total.weighted_sum.to_string(),
    mean: mean_text(total),
    parts: plan
    .segments()
    .map(p => Part::{
      start: p.start.to_string(),
      stop: p.stop.to_string(),
      row: p.sample.map(h => h.row),
    }),
  }
  {
    selected,
    decisions,
    evidence,
    matched: counts.matched(),
    future: counts.later,
    reachable,
    threshold,
    window,
  }
}

///|
#derive(ToJson)
priv struct Problem {
  error : String
}

///|
/// Run the same public operations used by command-line consumers.
#export_name("analyze")
pub fn evaluate(input : String) -> String {
  let request : Request = try {
    let parsed = @json.parse(
      input,
      reject_duplicate_keys=true,
      preserve_number_repr=true,
    )
    // Replaying an export uses the original input, never a cached decision.
    let model = match parsed {
      { "input": source, "result": _, .. } => source
      _ => parsed
    }
    @json.from_json(model)
  } catch {
    _ =>
      return @json.to_json(Problem::{
        error: "请检查 JSON 格式，时间和读数需用引号括起",
      }).stringify()
  }
  let answer = analyze(request) catch {
    Invalid(message) =>
      return @json.to_json(Problem::{ error: message, }).stringify()
  }
  @json.to_json(answer).stringify()
}
