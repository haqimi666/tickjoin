import { analyze } from "./_build/js/release/build/local/tickjoin_lab/tickjoin_lab.js";
import { chart, formatMean, keyName, sampleRows, escapeText as esc } from "./chart.mjs";
import { example, collectFrames, readRecords, writeRecords } from "./records.mjs";

const el = (id) => document.getElementById(id);
const text = (id, value) => {
  el(id).textContent = value;
};
const relation = {
  earlier: "较早",
  same: "同刻",
  later: "未来",
  unknown_key: "缺少键",
  exact_excluded: "排除同刻",
  no_candidate: "方向不符",
  too_far: "超出时差",
};
const tone = (status) =>
  status === "later" ? "warn" : ["earlier", "same"].includes(status) ? "good" : "quiet";
let data,
  report,
  collecting = false;

function message(error = "") {
  el("message").hidden = !error;
  text("message", error);
}

function showRecords(raw) {
  const next = readRecords(raw, analyze);
  data = next.input;
  report = next.result;
  message();
  el("limit").value = data.tolerance;
  el("hold").value = data.hold;
  el("allow").checked = data.allow_exact;
  el("tie").value = data.later ? "later" : "earlier";
  for (const id of ["limit", "hold"]) {
    const field = el(id);
    field.removeAttribute("aria-invalid");
    field.style.setProperty("--digits", Math.min(24, field.value.length + 1) + "ch");
  }
  render();
}

function setModel(model) {
  showRecords(JSON.stringify(model));
}

function refresh(change) {
  try {
    setModel({
      ...data,
      tolerance: el("limit").value.trim(),
      hold: el("hold").value.trim(),
      allow_exact: el("allow").checked,
      later: el("tie").value === "later",
      ...change,
    });
    return true;
  } catch (e) {
    message(e.message + "。仍显示上次有效结果。");
    for (const id of ["limit", "hold"]) {
      const value = el(id).value.trim();
      const valid =
        value === "" || (value.length <= 24 && /^[0-9]+$/.test(value) && BigInt(value) < 2n ** 64n);
      el(id).setAttribute("aria-invalid", String(!valid));
    }
    return false;
  }
}

const eventName = (e, i) => e.name || "事件 " + i;
const when = (t) => t + " " + data.unit;
const value = (v, unit) => (v == null ? "无读数" : esc(v) + "<small>" + esc(unit) + "</small>");
const source = (row) => (row == null ? "—" : "#" + row + " · " + when(data.samples[row].time));

function describe(d) {
  const hit = d.hit;
  if (hit) {
    const ref = "采样 #" + hit.row + "，" + when(hit.time) + "。";
    if (data.samples[hit.row].value == null)
      return ref + "已匹配到这一行，但它没有读数。区间使用同刻的最后一行。";
    if (d.status === "same") {
      const rule = data.direction === "forward" ? "第一行" : "最后一行";
      return (
        ref +
        (report.evidence.first !== report.evidence.last
          ? "同刻有多条记录，按原序取" + rule + "。"
          : "与事件处于同一时刻。")
      );
    }
    const options = report.evidence;
    if (
      data.direction === "nearest" &&
      options.before &&
      options.after &&
      options.before.distance === options.after.distance
    ) {
      return ref + "前后等距，取较" + (data.later ? "晚" : "早") + "的时刻。";
    }
    if (d.status === "later") return ref + "读数晚于事件，适合事后对照。";
    return (
      ref +
      (data.direction === "backward"
        ? "回看时只考虑不晚于事件的同键记录。"
        : "这是允许范围内最近的一条采样。")
    );
  }
  if (d.rejected)
    return (
      "采样 #" +
      d.rejected.row +
      " 相差 " +
      when(d.rejected.distance) +
      "，超过上限 " +
      when(data.tolerance) +
      "。"
    );
  if (d.status === "unknown_key") return "采样表没有这个键。增大时差也找不到对应记录。";
  if (d.status === "exact_excluded") return "排除同刻的采样后，指定方向没有剩余候选。";
  return "当前方向没有候选。可检查时间基准或切换匹配方向。";
}

function plot() {
  const visual = chart(data, report, el("plot").clientWidth);
  el("plot").innerHTML = visual.svg;
  text("origin", visual.origin);
}

function render() {
  const row = data.events[data.selected];
  const picked = report.decisions[data.selected];
  const h = picked.hit,
    proof = report.evidence;
  text("title", data.title);
  text("subtitle", data.note);
  for (const unit of document.querySelectorAll(".unit")) unit.textContent = data.unit;
  for (const b of document.querySelectorAll("[data-dir]")) {
    b.setAttribute("aria-pressed", String(b.dataset.dir === data.direction));
  }
  el("tie").disabled = data.direction !== "nearest";
  text("total", report.matched + " / " + data.events.length);
  text("future", report.future);
  text("key", keyName(row.key));
  el("key").title = keyName(row.key);
  text("selected-id", "#" + data.selected);
  text("selected", eventName(row, data.selected) + " · " + when(row.time));
  el("value").innerHTML = h ? value(data.samples[h.row].value, data.measure) : "未匹配";
  text(
    "relation",
    h && h.distance !== "0" ? relation[picked.status] + " " + when(h.distance) : relation[picked.status],
  );
  el("relation").className = tone(picked.status);
  text("why", describe(picked));
  const same =
    proof.first == null
      ? "—"
      : proof.first === proof.last
        ? source(proof.first)
        : `首行 #${proof.first} · 末行 #${proof.last}`;
  el("neighbors").innerHTML = [
    ["前一刻", source(proof.before?.row), "earlier"],
    ["同一刻", same, "same"],
    ["后一刻", source(proof.after?.row), "later"],
  ]
    .map(
      ([label, v, k]) =>
        `<div><dt>${label}</dt><dd class="${k === picked.status ? "chosen" : ""}">${esc(v)}</dd></div>`,
    )
    .join("");
  plot();

  text("n-events", data.events.length + " 条");
  text("counts", "时差单位 " + data.unit);
  el("rows").innerHTML = data.events
    .map((e, i) => {
      const d = report.decisions[i];
      return `<tr data-row="${i}" class="${i === data.selected ? "current" : ""}">
      <td><button class="pick" aria-pressed="${i === data.selected}"><span>#${i}</span>${esc(eventName(e, i))}</button></td>
      <td title="${esc(keyName(e.key))}">${esc(keyName(e.key))}</td><td>${esc(e.time)}</td>
      <td>${d.hit ? "#" + d.hit.row : "—"}</td><td>${d.hit ? esc(d.hit.distance) : "—"}</td>
      <td><span class="badge ${tone(d.status)}">${relation[d.status]}</span></td></tr>`;
    })
    .join("");
  const unmatched = data.events.length - report.reachable;
  text(
    "achievable",
    unmatched ? `仅调整时差，仍有 ${unmatched} 条无法匹配。` : "当前方向下每条事件都有候选。",
  );
  const threshold = report.threshold;
  el("apply").hidden = threshold == null;
  text("apply", threshold == null ? "" : `设为 ${when(threshold)}，匹配 ${report.reachable} 条`);

  const window = report.window;
  text("window", `${keyName(row.key)} · [${data.start}, ${data.stop}) ${data.unit}`);
  el("mean").innerHTML = value(formatMean(window), data.measure);
  const width = BigInt(window.known) + BigInt(window.missing);
  el("filled").style.width = Number((BigInt(window.known) * 10000n) / width) / 100 + "%";
  text("known", "有效 " + when(window.known));
  text("missing", "缺测 " + when(window.missing));
  text(
    "summary",
    window.mean == null
      ? "区间内没有有效读数，无法计算均值。"
      : `加权和 ${window.sum} ${data.measure}·${data.unit}。只用有效时长算均值，保持时长独立于上方的最大时差。`,
  );
  el("parts").innerHTML = window.parts
    .map((part) => {
      const reading = part.row == null ? null : data.samples[part.row].value;
      const result =
        part.row == null
          ? "缺测"
          : `#${part.row} · ${reading == null ? "缺值" : reading + " " + data.measure}`;
      return `<div><span>[${esc(part.start)}, ${esc(part.stop)})</span><span>${esc(result)}</span></div>`;
    })
    .join("");
}

function select(i, keyboard) {
  if (!refresh({ selected: i })) return;
  const current = el("rows").querySelector(".current button");
  if (keyboard) current.focus({ preventScroll: true });
  const list = el("rows").closest(".scroller");
  const box = current.getBoundingClientRect(),
    panel = list.getBoundingClientRect();
  if (box.top < panel.top + 35 || box.bottom > panel.bottom) {
    list.scrollTop += box.top - panel.top - 45;
  }
}

el("direction").onclick = (e) => {
  const b = e.target.closest("[data-dir]");
  if (b) refresh({ direction: b.dataset.dir });
};
el("plot").onclick = (e) => {
  const node = e.target.closest("[data-jump]");
  if (node) select(Number(node.dataset.jump), false);
};
el("rows").onclick = (e) => {
  const tr = e.target.closest("[data-row]");
  if (tr) select(Number(tr.dataset.row), e.detail === 0);
};
for (const id of ["limit", "hold"]) el(id).oninput = () => refresh({});
for (const id of ["tie", "allow"]) el(id).onchange = () => refresh({});
el("apply").onclick = () => refresh({ tolerance: report.threshold });
el("reset").onclick = () => setModel({ ...example });
el("inspect").onclick = () => {
  const rows = sampleRows(data, report);
  text("source-title", "同键采样 · " + rows.length + " 条");
  text("source-event", "#" + data.selected);
  text("source-key", keyName(data.events[data.selected].key));
  text("time-col", "时间（" + data.unit + "）");
  text("value-col", "读数（" + data.measure + "）");
  el("source-table").hidden = !rows.length;
  el("no-samples").hidden = rows.length > 0;
  el("observations").innerHTML = rows
    .map((s) => {
      const label =
        s.status === "selected"
          ? '<span class="badge good">选中</span>'
          : s.status === "rejected"
            ? '<span class="badge warn">超出时差</span>'
            : "—";
      return `<tr class="${s.status === "other" ? "" : "target"}">
      <td>#${s.row}</td><td>${esc(s.time)}</td>
      <td>${esc(s.value ?? "无读数")}</td><td>${label}</td></tr>`;
    })
    .join("");
  el("sources").showModal();
  const box = el("source-table");
  const target = box.querySelector(".target");
  box.scrollTop = target ? target.offsetTop - box.clientHeight / 2 : 0;
  box.scrollLeft = 0;
};
el("dismiss").onclick = () => el("sources").close();
el("edit").onclick = () => {
  el("raw").value = writeRecords(data);
  el("error").hidden = true;
  el("editor").showModal();
};
el("close").onclick = () => el("editor").close();
el("load").onclick = () => {
  const raw = el("raw").value;
  try {
    showRecords(raw);
    el("editor").close();
  } catch (e) {
    text("error", e instanceof SyntaxError ? "无法解析 JSON，请检查引号和逗号。" : e.message);
    el("error").hidden = false;
  }
};
el("save").onclick = () => {
  if (!refresh({})) return;
  const blob = new Blob([writeRecords(data, report)], {
    type: "application/json",
  });
  const a = document.createElement("a");
  a.href = URL.createObjectURL(blob);
  a.download = "tickjoin-result.json";
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
};
el("capture").onclick = async () => {
  if (collecting) return;
  collecting = true;
  const button = el("capture");
  button.querySelector("span").textContent = "正在采集…";
  for (const id of ["edit", "inspect", "capture", "reset"]) el(id).disabled = true;
  try {
    setModel(await collectFrames());
  } catch (e) {
    message(e.message);
  } finally {
    collecting = false;
    for (const id of ["edit", "inspect", "capture", "reset"]) el(id).disabled = false;
    button.querySelector("span").textContent = "采集帧回调";
  }
};

setModel({ ...example });
new ResizeObserver(plot).observe(el("plot"));
