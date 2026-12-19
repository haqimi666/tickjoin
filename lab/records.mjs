export const example = {
  title: "设备功率",
  note: "按任务发生的时间，查找同一设备的功率读数。",
  unit: "ms",
  measure: "W",
  start: "100",
  stop: "113",
  direction: "backward",
  tolerance: "4",
  hold: "4",
  allow_exact: true,
  later: false,
  selected: 0,
  events: [
    { key: "A", time: "104", name: "启动任务" },
    { key: "A", time: "105", name: "开始计算" },
    { key: "B", time: "104", name: "加载数据" },
    { key: "A", time: "107", name: "写回结果" },
    { key: "A", time: "114", name: "同步结束" },
    { key: "C", time: "108", name: "提交队列" },
  ],
  samples: [
    { key: "A", time: "105", value: "80" },
    { key: "B", time: "103", value: "210" },
    { key: "A", time: "100", value: "60" },
    { key: "A", time: "105", value: "86" },
    { key: "A", time: "109", value: "70" },
  ],
};

// Only observe this page, on request. Both callbacks read performance.now
// at entry. Frame spacing is distinct from time to the next callback.
export function collectFrames(host = globalThis) {
  return new Promise((resolve, reject) => {
    const start = host.performance.now();
    const clock = () => Math.round((host.performance.now() - start) * 1000);
    const events = [],
      samples = [];
    let last = null,
      frame,
      pulse;
    const cancel = () => {
      host.cancelAnimationFrame(frame);
      host.clearTimeout(pulse);
      host.clearTimeout(deadline);
    };
    const deadline = host.setTimeout(() => {
      cancel();
      reject(new Error("未收到足够的帧回调。请保持页面可见后重试。"));
    }, 3500);
    function timer() {
      const time = clock();
      events.push({ key: "页面", time: String(time), name: "定时回调 " + (events.length + 1) });
      if (events.length < 6) pulse = host.setTimeout(timer, 34);
    }
    function measure() {
      const now = clock();
      // The first frame can be a match even though its spacing is unknown.
      samples.push({ key: "页面", time: String(now), value: last == null ? null : String(now - last) });
      last = now;
      if (events.length === 6 && samples.length > 1 && now > Number(events[5].time)) {
        cancel();
        resolve({
          title: "帧回调间隔",
          note: "将定时器对到下一次帧回调。读数是相邻帧回调的间隔，时差是定时回调的等待时间。",
          unit: "µs",
          measure: "µs",
          start: "0",
          stop: String(now + 1),
          direction: "forward",
          tolerance: "25000",
          hold: "20000",
          allow_exact: false,
          later: false,
          selected: 0,
          events,
          samples,
        });
      } else {
        frame = host.requestAnimationFrame(measure);
      }
    }
    frame = host.requestAnimationFrame(measure);
    pulse = host.setTimeout(timer, 28);
  });
}

// Bound pasted text before parsing it. Keep only the fields consumed by
// the workbench, so exports have a bounded size even with escaped labels.
const pasteLimit = 1_000_000;

export function readRecords(raw, analyze) {
  if (raw.length > pasteLimit) throw new Error("一次最多粘贴 1,000,000 个字符。");
  const record = JSON.parse(raw);
  const model =
    record &&
    typeof record === "object" &&
    Object.hasOwn(record, "input") &&
    Object.hasOwn(record, "result")
      ? record.input
      : record;
  if (!Number.isInteger(model?.selected)) throw new Error("selected 应为事件原始行号，从 0 开始。");

  // Pass the original text through the duplicate-key check as well.
  const result = JSON.parse(analyze(raw));
  if (result.error) throw new Error(result.error);
  for (const [name, max] of [
    ["title", 48],
    ["unit", 10],
    ["measure", 12],
    ["note", 180],
  ]) {
    if (typeof model[name] !== "string" || model[name].length > max) {
      throw new Error(`${name} 应为不超过 ${max} 个字符的字符串。`);
    }
  }
  const {
    title,
    note,
    unit,
    measure,
    start,
    stop,
    direction,
    tolerance,
    hold,
    allow_exact,
    later,
    selected,
  } = model;
  const events = model.events.map(({ key, time, name }) => {
    if (key.length > 64 || (name != null && (typeof name !== "string" || name.length > 64))) {
      throw new Error("事件键和名称应为 64 个字符以内的字符串。");
    }
    return name == null ? { key, time } : { key, time, name };
  });
  const samples = model.samples.map(({ key, time, value }) => {
    if (key.length > 64) throw new Error("采样键不能超过 64 个字符。");
    return { key, time, value };
  });
  const input = {
    title,
    note,
    unit,
    measure,
    start,
    stop,
    direction,
    tolerance,
    hold,
    allow_exact,
    later,
    selected,
    events,
    samples,
  };
  return { input, result };
}

// Use the same serializer for the editor and the exported result. Large
// captures stay compact even when their indented form is much larger.
export function writeRecords(input, result) {
  const value = result === undefined ? input : { input, result };
  const pretty = JSON.stringify(value, null, 2);
  return pretty.length > 250_000 ? JSON.stringify(value) : pretty;
}
