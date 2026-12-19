///|
extern "js" fn reject(message : String) -> Bytes =
  #| (message) => { throw new Error(message) }

///|
/// Take two Arrow IPC files and an optional decimal distance. The host
/// deals with paths and exclusive file creation. Bytes cross as Uint8Array.
#export_name("joinIpc")
pub fn join_ipc(
  left : Bytes,
  right : Bytes,
  direction : String,
  limit : String,
  allow_exact : Bool,
  later : Bool,
  status : Bool,
) -> Bytes {
  let direction : @tickjoin.Direction = match direction {
    "backward" => Backward
    "forward" => Forward
    "nearest" => Nearest
    _ => return reject("direction must be backward, forward or nearest")
  }
  let tolerance = if limit == "" {
    None
  } else {
    if !limit.iter().all(c => c >= '0' && c <= '9') {
      return reject("expected an unsigned decimal distance")
    }
    let distance = @string.parse_uint64(limit, radix=10) catch {
      _ => return reject("expected an unsigned decimal distance")
    }
    Some(distance)
  }
  let options = @tickjoin.policy(
    direction~,
    allow_exact~,
    tolerance?,
    tie=if later { Later } else { Earlier },
  )
  try {
    let events = @arrow.Table::from_file(left)
    let samples = @arrow.Table::from_file(right)
    @adapter.annotate(events, samples, policy=options, status~).to_file()
  } catch {
    e => reject(@debug.to_string(e))
  }
}
