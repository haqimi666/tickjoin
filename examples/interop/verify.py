"""Round-trip PyArrow files through the compiled MoonBit adapter."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

import pyarrow as pa
from pyarrow import ipc


HERE = Path(__file__).resolve().parent


def write(path, table, batch_size):
    with path.open("wb") as file, ipc.new_file(file, table.schema) as writer:
        writer.write_table(table, max_chunksize=batch_size)


def align(events, samples, output, *args, error=None):
    result = run(
        ["node", str(HERE / "align.mjs"), events, samples, output, *args],
        capture_output=True,
        text=True,
        encoding="utf8",
    )
    if error:
        assert result.returncode != 0 and error in result.stderr, result.stderr
        return
    assert result.returncode == 0, result.stderr
    with ipc.open_file(pa.BufferReader(output.read_bytes())) as reader:
        return reader.read_all(), reader.num_record_batches


def check(folder):
    left = folder / "events.arrow"
    right = folder / "samples.arrow"
    out = folder / "joined.arrow"
    base = 1_700_000_000_000_000_000
    clock = pa.timestamp("ns", tz="UTC")
    events = pa.table({
        "key": ["A", "阀门", "A", "none", "A"],
        "time": pa.array([base + n for n in [4, 7, 5, 6, 13]], type=clock),
        "cost": pa.array([0, None, -6, 1, 20], type=pa.int32()),
    }).replace_schema_metadata({"clock": "run-4"})
    samples = pa.table({
        "key": pa.array(["A", "阀门", "A", "A", "A"], type=pa.large_string()),
        "time": pa.array([base + n for n in [5, 7, 2, 5, 9]], type=clock),
        "watts": [80, 155, 60, 86, 70],
    })
    write(left, events, 2)
    write(right, samples, 2)
    result, batches = align(left, right, out, "--tolerance", "3")
    assert batches == 3
    assert result.select(events.column_names).equals(events, check_metadata=True)
    assert result["tj_row"].type == pa.int32()
    assert result["tj_time"].type == clock
    assert result["tj_gap"].type == pa.uint64()
    assert result["tj_row"].to_pylist() == [2, 1, 3, None, None]
    assert result["tj_time"].cast(pa.int64()).to_pylist() == [
        base + 2, base + 7, base + 5, None, None,
    ]
    assert result["tj_gap"].to_pylist() == [2, 0, 0, None, None]
    watts = samples["watts"].take(result["tj_row"]).to_pylist()
    assert watts == [60, 155, 86, None, None]
    details, _ = align(left, right, folder / "details.arrow",
                       "--tolerance", "003", "--status")
    assert details["tj_status"].to_pylist() == [
        "earlier", "same", "same", "unknown_key", "too_far",
    ]
    assert not details.schema.field("tj_status").nullable
    assert details.drop(["tj_status"]).equals(result, check_metadata=True)
    original = out.read_bytes()
    align(left, right, out, error="EEXIST")
    assert original == out.read_bytes()

    strict, _ = align(left, right, folder / "strict.arrow",
                      "--direction", "forward", "--strict")
    assert strict["tj_row"].to_pylist() == [0, None, 4, None, None]
    bad = folder / "invalid.arrow"
    align(left, right, bad, "--tolerance", "18446744073709551616",
          error="distance")
    align(left, right, bad, "--later", error="nearest")
    align(left, right, bad, "--tolerance", "3_4", error="distance")
    write(right, samples.set_column(1, "time", samples["time"].cast(pa.int64())), 2)
    align(left, right, bad, error="clocks")
    assert not bad.exists()

    edge = pa.table({"key": ["k"], "time": [2**63 - 1]})
    write(left, edge, 1)
    write(right, pa.table({"key": ["k"], "time": [-(2**63)]}), 1)
    wide, _ = align(left, right, folder / "wide.arrow", "--tolerance", str(2**64 - 1))
    assert wide["tj_gap"].to_pylist() == [2**64 - 1]
    duplicate = folder / "duplicate.arrow"
    write(duplicate, pa.table([["A"], [1], [1], [2]], names=["key", "time", "a", "a"]), 1)
    align(duplicate, right, bad, error="duplicate field: a")
    align(left, duplicate, bad, error="duplicate field: a")
    write(right, pa.table({"key": ["k", "k"], "time": [4, None]}), 1)
    align(left, right, bad, error="sample row 1 has a null time")
    assert not bad.exists()
    print("PyArrow", pa.__version__, "verified 3 event batches, selected watts", watts)
    print("Preserved nanoseconds, metadata, payloads, nulls and the full UInt64 gap.")


if __name__ == "__main__":
    with TemporaryDirectory() as name:
        check(Path(name))
