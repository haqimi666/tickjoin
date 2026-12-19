"""Check the public Arrow command against pandas and integer enumeration."""
from itertools import product
from pathlib import Path
from random import Random
from tempfile import TemporaryDirectory

import pandas as pd
import pyarrow as pa

from projected import align_tables
from verify import align, write


def compare(folder, events, samples, cases, oracle):
    left = folder / "events.arrow"
    right = folder / "samples.arrow"
    write(left, pa.table(events), 127)
    write(right, pa.table(samples), 83)
    count = 0
    for i, (direction, strict, limit, later) in enumerate(cases):
        arguments = ["--direction", direction]
        if strict:
            arguments.append("--strict")
        if limit is not None:
            arguments.extend(["--tolerance", str(limit)])
        if later:
            arguments.append("--later")
        table, _ = align(left, right, folder / f"{oracle.__name__}-{i}.arrow", *arguments)
        rows = oracle(events, samples, direction, strict, limit, later)
        assert table.num_rows == len(rows) == len(events["time"])
        for j, row in enumerate(rows):
            source = None if row is None else samples["time"][row]
            gap = None if row is None else abs(events["time"][j] - source)
            actual = tuple(table[name][j].as_py() for name in ("tj_row", "tj_time", "tj_gap"))
            if actual != (row, source, gap):
                raise AssertionError((arguments, j, actual, (row, source, gap)))
            count += 1
    return count


def pandas_rows(events, samples, direction, strict, limit, later):
    assert not later
    a = pd.DataFrame(events)
    b = pd.DataFrame(samples)
    a["original"] = a.index
    b["source"] = pd.array(b.index, dtype="Int64")
    joined = pd.merge_asof(
        a.sort_values("time", kind="stable"),
        b.sort_values("time", kind="stable"),
        on="time",
        by="key",
        direction=direction,
        tolerance=limit,
        allow_exact_matches=not strict,
    )
    return [None if pd.isna(i) else int(i)
            for i in joined.sort_values("original")["source"]]


def integer_rows(events, samples, direction, strict, limit, later):
    results = []
    for key, query in zip(events["key"], events["time"]):
        candidates = []
        for i, (group, time) in enumerate(zip(samples["key"], samples["time"])):
            if group != key or (strict and query == time):
                continue
            if direction == "forward" and time < query:
                continue
            if direction == "backward" and time > query:
                continue
            gap = abs(query - time)
            if limit is not None and gap > limit:
                continue
            choose_last = time < query or (time == query and direction != "forward")
            candidates.append((gap, -time if later else time, -i if choose_last else i, i))
        results.append(min(candidates)[-1] if candidates else None)
    return results


def verify(folder):
    frame = pd.DataFrame({
        "key": pd.Categorical(["A", "B"]),
        "time": [1, 3],
        "phase": pd.Categorical(["ok", "idle"]),
    })
    table = pa.Table.from_pandas(frame)
    annotated = align_tables(table, table)
    pd.testing.assert_frame_equal(annotated.select(table.column_names).to_pandas(), frame)
    assert annotated["tj_row"].to_pylist() == [0, 1]

    random = Random(1729)
    directions = ("backward", "forward", "nearest")
    keys = ["A", "B", "电机", ""]
    base = 1_700_000_000_000_000_000

    def generate(n, groups):
        return {
            "key": [random.choice(groups) for _ in range(n)],
            "time": [base + random.randint(-512, 512) for _ in range(n)],
        }

    checks = compare(
        folder, generate(2048, keys + ["other"]), generate(4096, keys),
        product(directions, [False, True], [None, 0, 3], [False]),
        pandas_rows,
    )
    print(f"pandas {pd.__version__} verified {checks} event results")
    low, high = -(2**63), 2**63 - 1
    events = {"key": ["A"] * 7 + ["B", "B", "C", "C"],
              "time": [low, low + 1, -1, 0, 1, high - 1, high, high, low, high, low]}
    samples = {"key": ["A"] * 6 + ["B", "C"],
               "time": [low, high, -1, 1, -1, 1, low, high]}
    cases = (
        (direction, strict, limit, later)
        for direction, strict, limit in product(
            directions, [False, True], [None, 0, 1, 2**64 - 2, 2**64 - 1]
        )
        for later in ([False, True] if direction == "nearest" else [False])
    )
    checks = compare(folder, events, samples, cases, integer_rows)
    print(f"Python integer scan verified {checks} event results at the clock limits")


if __name__ == "__main__":
    with TemporaryDirectory() as directory:
        verify(Path(directory))
