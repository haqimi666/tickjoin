"""Match PyArrow tables without serializing their payload columns."""

from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

import pyarrow as pa
from pyarrow import ipc


BRIDGE = Path(__file__).resolve().with_name("align.mjs")


def _project(table, side):
    names = table.column_names
    if len(set(names)) != len(names):
        raise ValueError(f"{side}: duplicate field names")
    for name in ("key", "time"):
        if name not in names:
            raise ValueError(f"{side}: missing {name}")
    key = table["key"]
    kind = key.type.value_type if pa.types.is_dictionary(key.type) else key.type
    if not (pa.types.is_string(kind) or pa.types.is_large_string(kind)):
        raise ValueError(f"{side}: expected string keys")
    if pa.types.is_dictionary(key.type):
        key = key.cast(kind)
    clock = table["time"]
    if not (pa.types.is_int64(clock.type) or pa.types.is_timestamp(clock.type)):
        raise ValueError(f"{side}: expected Int64 or Timestamp times")
    # Rebuild the schema so payload metadata never crosses the bridge.
    return pa.table({"key": key, "time": clock})


def align_tables(events, samples, *, direction="backward", tolerance=None,
                 strict=False, later=False, status=False):
    """Append match fields to the original events. Only key and time travel to MoonBit."""
    left = _project(events, "events")
    right = _project(samples, "samples")
    fields = ["tj_row", "tj_time", "tj_gap"]
    if status:
        fields.append("tj_status")
    for name in fields:
        if name in events.column_names:
            raise ValueError(f"events: output field already exists: {name}")
    args = [f"--direction={direction}"]
    if tolerance is not None:
        if type(tolerance) is not int or not 0 <= tolerance < 2**64:
            raise ValueError("tolerance must be an unsigned 64-bit integer")
        args.append(f"--tolerance={tolerance}")
    for enabled, flag in [(strict, "--strict"), (later, "--later"), (status, "--status")]:
        if not isinstance(enabled, bool):
            raise TypeError(f"{flag} expects a boolean")
        if enabled:
            args.append(flag)

    with TemporaryDirectory() as temp:
        folder = Path(temp)
        for name, table in [("events", left), ("samples", right)]:
            with (folder / name).open("wb") as f, ipc.new_file(f, table.schema) as writer:
                writer.write_table(table)
        command = ["node", str(BRIDGE), "events", "samples", "output", *args]
        result = run(command, cwd=folder, capture_output=True)
        if result.returncode:
            raise ValueError(result.stderr.decode("utf8", errors="replace").strip())
        with ipc.open_file(pa.BufferReader((folder / "output").read_bytes())) as reader:
            matched = reader.read_all()

    for name in fields:
        events = events.append_column(matched.schema.field(name), matched[name])
    return events
