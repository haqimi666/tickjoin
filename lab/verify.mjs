// Import the modules in the built page, not a second build of the library.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const html = readFileSync(new URL("_build/TickJoin.html", import.meta.url), "utf8");
assert(!/<(?:link|script|img)\s[^>]*\b(?:src|href)\s*=/i.test(html));
const imports = [...html.matchAll(/from "(data:text\/javascript;base64,[^"]+)"/g)];
assert.equal(imports.length, 3);
const modules = Object.assign({}, ...(await Promise.all(imports.map((m) => import(m[1])))));
const {
  analyze,
  chart,
  formatMean,
  example,
  collectFrames,
  readRecords,
  writeRecords,
  keyName,
  sampleRows,
} = modules;
const run = (data) => JSON.parse(analyze(JSON.stringify({ ...example, ...data })));
const guide = readFileSync(new URL("README.md", import.meta.url), "utf8");
const valve = JSON.parse(guide.match(/```json\s+([\s\S]+?)\s+```/)[1]);
const check = JSON.parse(analyze(JSON.stringify(valve)));
assert.deepEqual(check.decisions[0].hit, { row: 1, time: "12", distance: "2" });
assert.equal(check.window.mean, "20");
assert.equal(check.window.missing, "2");
// A compact record set used to fit while the input in its export did not.
const key = "\x01".repeat(64);
const long = {
  ...example,
  events: [{ key, time: "101" }],
  samples: Array(512).fill({ key, time: "100".padStart(24, "0"), value: "1".padStart(24, "0") }),
};
const crowded = {
  ...long,
  events: Array(128).fill({ key, time: "101".padStart(24, "0"), name: "\x02".repeat(64) }),
  title: "\x03".repeat(48),
  note: "\x04".repeat(180),
  unit: "\x05".repeat(10),
  measure: "\x06".repeat(12),
};
assert.ok(JSON.stringify(long).length < 250000);
assert.ok(JSON.stringify(long, null, 2).length > 250000);
for (const input of [example, valve, long, crowded, { ...example, samples: [] }]) {
  const actual = readRecords(writeRecords(input), analyze);
  assert.deepEqual(actual.input, input);
  const saved = writeRecords(actual.input, actual.result);
  assert.ok(saved.length < 1_000_000);
  assert.deepEqual(readRecords(saved, analyze), actual);
  assert.deepEqual(readRecords(JSON.stringify(JSON.parse(saved).input, null, 2), analyze), actual);
  const legacy = JSON.stringify({ input, result: { matched: -1 } }, null, 2);
  assert.deepEqual(readRecords(legacy, analyze), actual);
}
// A JSON number can round to an in-range integer while parsing. Use the
// source token for the index, including when replaying an exported session.
const withRow = (token) => JSON.stringify(example).replace('"selected":0', '"selected":' + token);
for (const token of [
  "1e-999",
  "-1e-999",
  "1.000000000000000000001",
  "0.99999999999999999999",
  "10000000000000000001e-19",
  "1.10e-1",
  "0.10e-99999999999999999999",
]) {
  for (const raw of [withRow(token), '{"input":' + withRow(token) + ',"result":{}}']) {
    assert.match(JSON.parse(analyze(raw)).error, /selected/);
    assert.throws(() => readRecords(raw, analyze), /selected/);
  }
}
for (const [token, row] of [
  ["-0.0e-999", 0],
  ["0e-99999999999999999999", 0],
  ["1.00", 1],
  ["20.0e-1", 2],
  ["0.003E+3", 3],
  ["400e-2", 4],
  ["5.0000000000000000000", 5],
]) {
  const raw = '{"input":' + withRow(token) + ',"result":{"selected":1e-999}}';
  const read = readRecords(raw, analyze);
  assert.ok(read.input.selected === row);
  assert.deepEqual({ selected: read.input.selected, ...read.result }, run({ selected: row }));
}

// A rounded exponent used to select group B in the table and group A
// for the window. All of these tokens denote row 10, even on first load.
const twoGroups = {
  ...example,
  events: Array.from({ length: 11 }, (_, i) => ({ key: i === 10 ? "B" : "A", time: "100" })),
  samples: [
    { key: "A", time: "100", value: "1" },
    { key: "B", time: "100", value: "10" },
  ],
};
for (const token of [
  "10",
  "0." + "0".repeat(99_999) + "1e100001",
  "1" + "0".repeat(100_002) + "e-100001",
  "1e+" + "0".repeat(100_001) + "1",
]) {
  const raw = JSON.stringify(twoGroups).replace('"selected":0', '"selected":' + token);
  const session = readRecords(raw, analyze);
  const { input, result } = session;
  assert.equal(input.selected, 10);
  assert.equal(input.events[input.selected].key, "B");
  assert.equal(result.decisions[input.selected].hit.row, 1);
  assert.equal(result.evidence.first, 1);
  assert.equal(result.window.mean, "10");
  assert.deepEqual(readRecords(writeRecords(input, result), analyze), session);
}

const extras = { ...example, other: "not a workbench field" };
assert.deepEqual(readRecords(JSON.stringify(extras), analyze).input, example);
const duplicate = JSON.stringify({ input: example, result: {} }).replace(
  '{"title"',
  '{"selected":1,"title"',
);
assert.throws(() => readRecords(duplicate, analyze), /JSON/);
assert.throws(() => readRecords(" ".repeat(1000001), analyze), /1,000,000/);
for (const bad of [
  { title: 0 },
  { selected: 2.5 },
  { measure: "x".repeat(13) },
  { events: [{ key, time: "0", name: "x".repeat(65) }] },
  { samples: [{ key: key + "a", time: "0", value: null }] },
]) {
  assert.throws(() => readRecords(JSON.stringify({ ...example, ...bad }), analyze));
}
// Empty and literal keys can share a timestamp and still select different rows.
const names = [
  "",
  "空字符串",
  " ",
  "  ",
  "\u0000",
  "\n",
  "\\n",
  "\u200b",
  "\\u200b",
  "é",
  "e\u0301",
  'A"<&',
  "📡",
  "\u{E0001}",
];
const labels = names.map(keyName);
assert.equal(new Set(labels).size, names.length);
assert.equal(labels[0], '""');
assert.equal(labels[1], '"空字符串"');
assert.deepEqual(
  labels.map((v) => JSON.parse(v)),
  names,
);
assert.ok(labels.every((v) => !/[\s\p{Cf}]/u.test(v)));
const distinct = {
  ...example,
  events: names.map((key) => ({ key, time: "100" })),
  samples: names.map((key, i) => ({ key, time: "100", value: i === 1 ? "48" : String(i + 12) })),
};
for (let i = 0; i < names.length; i++) {
  const model = { ...distinct, selected: i };
  const report = run(model);
  assert.equal(report.decisions[i].hit.row, i);
  assert.equal(report.window.mean, model.samples[i].value);
  assert.deepEqual(sampleRows(model, report), [
    { row: i, time: "100", value: model.samples[i].value, status: "selected" },
  ]);
}
const traceRows = (selected) =>
  sampleRows({ ...example, selected }, run({ selected })).map((s) => [s.row, s.status]);
assert.deepEqual(traceRows(1), [
  [0, "other"],
  [2, "other"],
  [3, "selected"],
  [4, "other"],
]);
assert.deepEqual(traceRows(4).at(-1), [4, "rejected"]);
assert.deepEqual(traceRows(5), []);
assert.equal(sampleRows(crowded, run(crowded)).at(-1).status, "selected");
const base = run({});
assert.deepEqual([base.matched, base.future, base.reachable, base.threshold], [4, 0, 5, "5"]);
assert.deepEqual(
  base.decisions.map((d) => d.hit?.row),
  [2, 3, 1, 3, undefined, undefined],
);
assert.deepEqual(base.decisions[4].rejected, { row: 4, time: "109", distance: "5" });
assert.equal(base.decisions[5].status, "unknown_key");
assert.deepEqual(base.window, {
  known: "12",
  missing: "1",
  sum: "864",
  mean: "72",
  parts: [
    { start: "100", stop: "104", row: 2 },
    { start: "104", stop: "105" },
    { start: "105", stop: "109", row: 3 },
    { start: "109", stop: "113", row: 4 },
  ],
});
assert.equal(run({ tolerance: "3" }).matched, 3);
assert.equal(run({ tolerance: base.threshold }).matched, base.reachable);
assert.equal(run({ tolerance: "0" }).matched, 1);
assert.equal(run({ allow_exact: false, tolerance: "0" }).matched, 0);
assert.equal(run({ direction: "forward" }).decisions[1].hit.row, 0);
for (const later of [false, true]) {
  const nearest = run({ direction: "nearest", later, selected: 3 });
  assert.equal(nearest.decisions[0].hit.row, 0);
  assert.equal(nearest.decisions[3].hit.row, later ? 4 : 3);
  assert.equal(nearest.future, later ? 2 : 1);
}
const strict = run({ direction: "nearest", allow_exact: false, selected: 1, tolerance: "3" });
assert.equal(strict.decisions[1].rejected.row, 4);
assert.deepEqual([strict.evidence.first, strict.evidence.last], [0, 3]);
assert.equal(run({ samples: [] }).reachable, 0);
assert.equal(run({ hold: "0" }).window.missing, "13");
for (const value of ["0", null]) {
  const result = run({ samples: [{ time: "100", key: "A", value }], hold: "" });
  assert.equal(result.decisions[0].hit.row, 0);
  assert.equal(result.window.known, value === null ? "0" : "13");
  assert.equal(formatMean(result.window), value);
}

const min = "-9223372036854775808",
  max = "9223372036854775807",
  span = "18446744073709551615";
const edge = {
  ...example,
  start: min,
  stop: max,
  tolerance: span,
  hold: "",
  events: [{ key: "", time: max }],
  samples: [{ key: "", time: min, value: max }],
};
for (const value of [min, max]) {
  const result = run({ ...edge, samples: [{ ...edge.samples[0], value }] });
  assert.equal(result.decisions[0].hit.distance, span);
  assert.equal(result.window.sum, String(BigInt(span) * BigInt(value)));
  assert.equal(result.window.mean, value);
  assert.equal(formatMean(result.window), value);
}
assert.equal(
  run({ ...edge, events: [{ key: "", time: min }], allow_exact: false }).decisions[0].status,
  "exact_excluded",
);
assert.equal(run({ ...edge, direction: "forward" }).decisions[0].status, "no_candidate");
assert.equal(formatMean({ sum: "-1", known: "8" }), "-0.125");
assert.equal(formatMean({ sum: "-1", known: "3" }), "-0.333333…");
assert.equal(formatMean({ sum: "1", known: span }), "0.0000000000000000000542101…");

const dense = {
  ...example,
  events: Array(128).fill(example.events[0]),
  samples: Array(512).fill(example.samples[2]),
  selected: 127,
};
assert.equal(run(dense).matched, 128);
for (const patch of [
  { events: [] },
  { selected: -1 },
  { selected: 0.5 },
  { selected: 6 },
  { start: "113" },
  { stop: "90" },
  { start: "-9223372036854775809" },
  { stop: "9223372036854775808" },
  { direction: "both" },
  { hold: "-1" },
  { tolerance: "18446744073709551616" },
  { tolerance: "1e2" },
  { tolerance: "0".repeat(25) },
  { allow_exact: "true" },
  { later: 1 },
  { events: [{ key: null, time: "100" }] },
  { samples: [{ key: "A", time: 100, value: "0" }] },
  { samples: [{ key: "A", time: "100", value: 2 }] },
  { samples: [{ key: "A", time: "-" }] },
  { events: [...dense.events, example.events[0]] },
  { samples: [...dense.samples, example.samples[0]] },
])
  assert.ok(run(patch).error, JSON.stringify(patch).slice(0, 120));
for (const raw of ["{", JSON.stringify(example).replace("{", '{"selected":0,')]) {
  assert.ok(JSON.parse(analyze(raw)).error);
}

for (const model of [example, edge, dense, { ...example, selected: 5 }, { ...example, unit: "<x>&" }]) {
  const report = run(model);
  for (const width of [250, 331, 880, 1350]) {
    const { svg } = chart(model, report, width);
    assert.ok(svg.startsWith("<svg") && svg.endsWith("</svg>"));
    assert(!/NaN|Infinity|<x>/.test(svg));
    assert.ok(svg.includes(`data-event="${model.selected}"`));
  }
}

// Projected coordinates can coincide even when the 64-bit times differ.
// Following each click must visit the original row, not a sorted index.
function targets(model, width = 331) {
  const { svg } = chart(model, run(model), width);
  const links = [...svg.matchAll(/<g data-event="(\d+)" data-jump="(\d+)"/g)];
  const boxes = [...svg.matchAll(/<rect x="([\d.]+)" y="45" width="([\d.]+)" height="24"/g)]
    .map(([, start, size]) => [Number(start), Number(size)])
    .sort((a, b) => a[0] - b[0]);
  assert.equal(boxes.length, links.length);
  for (const [i, [start, size]] of boxes.entries()) {
    assert.ok(size > 0);
    if (i) assert.ok(boxes[i - 1][0] + boxes[i - 1][1] <= start);
  }
  return links.map(([, row, next]) => [Number(row), Number(next)]).sort((a, b) => a[0] - b[0]);
}
const shared = {
  ...example,
  events: [
    example.events[0],
    example.events[2],
    { key: "A", time: "0104", name: "第二次启动" },
    example.events[3],
  ],
};
assert.deepEqual(targets(shared), [
  [0, 2],
  [3, 3],
]);
assert.ok(chart(shared, run(shared), 331).svg.includes(">#0 ×2</text>"));
assert.deepEqual(targets({ ...shared, selected: 2 }), [
  [2, 0],
  [3, 3],
]);
assert.deepEqual(targets({ ...shared, selected: 3 }), [
  [0, 0],
  [3, 3],
]);
assert.deepEqual(targets({ ...shared, selected: 1 }), [[1, 1]]);
for (let selected = 0; selected < dense.events.length; selected++) {
  assert.deepEqual(targets({ ...dense, selected, samples: [] }), [
    [selected, (selected + 1) % dense.events.length],
  ]);
}
const compressed = {
  ...edge,
  events: [
    { key: "", time: "100" },
    { key: "", time: "101" },
  ],
};
assert.deepEqual(targets(compressed), [[0, 1]]);
assert.deepEqual(targets({ ...compressed, selected: 1 }), [[1, 0]]);
assert.notEqual(run(compressed).decisions[0].hit.distance, run(compressed).decisions[1].hit.distance);
const neighbors = {
  ...example,
  start: "0",
  stop: "187",
  events: Array.from({ length: 128 }, (_, i) => ({ key: "A", time: String(i) })),
};
assert.equal(targets(neighbors, 250).length, neighbors.events.length);

// Reproduce a timer firing before the very first frame. Its match must be
// preserved even though there is no preceding frame to supply an interval.
let elapsed = 0,
  frame,
  timer;
const capture = collectFrames({
  performance: { now: () => elapsed },
  requestAnimationFrame: (fn) => {
    frame = fn;
  },
  cancelAnimationFrame() {},
  setTimeout(fn, ms) {
    if (ms < 1000) timer = fn;
  },
  clearTimeout() {},
});
for (let i = 0; i < 6; i++) {
  elapsed += 34;
  timer();
  elapsed += 4;
  frame();
}
const trace = await capture;
assert.equal(trace.samples[0].value, null);
assert.equal(trace.samples[1].value, "38000");
const measured = run(trace);
assert.equal(measured.future, 6);
assert.deepEqual(
  measured.decisions.map((d) => d.hit.row),
  [0, 1, 2, 3, 4, 5],
);
console.log(
  "Offline page passed: selection, intervals, clocks, validation, replay, charts and frame callbacks.",
);
