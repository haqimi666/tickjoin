"""Round-trip PyArrow files through the compiled MoonBit adapter."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

import pyarrow as pa
from pyarrow import ipc

from projected import align_tables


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


def check_projected(folder):
    # A common categorical representation cannot be decoded as a whole IPC
    # table by MoonArrow 0.2.3. Its data need not enter the time index.
    def category(values, kind):
        return pa.array(values, type=kind).dictionary_encode().cast(
            pa.dictionary(pa.int8(), kind)
        )

    plain = pa.table({"key": ["A", "B", "A"], "time": [10, 1, 12]})
    left = folder / "plain.arrow"
    right = folder / "category.arrow"
    unused = folder / "unwritten.arrow"
    write(left, plain, 2)
    for kind in [pa.string(), pa.large_string()]:
        payload = category(["ok", None, "warm"], kind)
        source = plain.append_column("phase", payload)
        write(right, source, 2)
        align(left, right, unused, error="samples IPC: Unsupported")
        align(right, left, unused, error="events IPC: Unsupported")
        assert not unused.exists()
        result = align_tables(source, source)
        assert result["tj_row"].to_pylist() == [0, 1, 2]
        assert result.select(source.column_names).equals(source, check_metadata=True)

    # Some tools use the bits of a NaN as a tag. Keep those bytes out of
    # numeric conversion and verify that the result still owns the same buffer.
    for unsigned, floating, words in [
        (pa.uint32(), pa.float32(), [0x7F800005, 0xFFC12345, 1 << 31]),
        (pa.uint64(), pa.float64(), [0x7FF0000000000005, 0xFFF8000000001234, 1 << 63]),
    ]:
        tags = pa.array(words, type=unsigned).view(floating)
        labeled = plain.append_column("tag", tags)
        annotated = align_tables(labeled, plain)
        saved = annotated["tag"].chunk(0)
        assert saved.buffers()[1].address == tags.buffers()[1].address
        assert saved.view(unsigned).to_pylist() == words
        path = folder / f"projected-{floating.bit_width}.arrow"
        write(path, annotated, 2)
        with ipc.open_file(path) as reader:
            column = reader.read_all()["tag"].combine_chunks()
            assert column.view(unsigned).to_pylist() == words

    series = pa.table({
        "key": category(["A", "B", "A", "A"], pa.large_string()),
        "time": [10, 1, 14, 10],
        "reading": pa.array([10, 11, None, 12], pa.decimal128(8, 0)),
    })
    events = plain.append_column("phase", category(["ok", None, "warm"], pa.large_string()))
    events = events.replace_schema_metadata({b"source": b"run-5"})
    events = pa.concat_tables([events.slice(0, 1), events.slice(1)])
    joined = align_tables(events, series, direction="nearest", tolerance=2,
                          later=True, status=True)
    assert joined.select(events.column_names).equals(events, check_metadata=True)
    assert joined["tj_row"].to_pylist() == [3, 1, 2]
    assert joined["tj_status"].to_pylist() == ["same", "same", "later"]
    assert not joined.schema.field("tj_status").nullable
    assert align_tables(events, series, strict=True)["tj_row"].to_pylist() == [None, None, 3]
    assert align_tables(events.slice(0, 0), series).num_rows == 0
    gaps = align_tables(events, series.slice(0, 0), status=True)
    assert gaps["tj_status"].to_pylist() == ["unknown_key"] * 3

    def rejected(table, expected, **options):
        try:
            align_tables(table, series, **options)
        except ValueError as error:
            assert expected in str(error), str(error)
        else:
            raise AssertionError(expected)

    rejected(joined, "output field")
    rejected(events.append_column("phase", events["phase"]), "duplicate")
    rejected(events.drop(["key"]), "missing key")
    rejected(events, "unsigned", tolerance=2**64)
    rejected(events, "nearest", later=True)
    rejected(events.set_column(1, "time", pa.array([1, None, 2])), "null time")
    print("Checked projected dictionaries, decimals, floating-point bits and both input diagnostics.")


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
        check_projected(Path(name))
