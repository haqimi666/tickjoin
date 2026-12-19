// Draw only the rows and intervals returned by the MoonBit engine. Use
// BigInt before scaling so that adjacent nanoseconds remain distinguishable.
export const escapeText = (value) =>
  String(value).replace(
    /[&<>"']/g,
    (c) =>
      ({
        "&": "&amp;",
        "<": "&lt;",
        ">": "&gt;",
        '"': "&quot;",
        "'": "&#39;",
      })[c],
  );

// Quote keys and escape whitespace, invisible characters and combining
// marks. The label is itself a JSON string that decodes to the exact key.
export function keyName(key) {
  return JSON.stringify(key).replace(
    /[\p{White_Space}\p{Default_Ignorable_Code_Point}\p{Cc}\p{Cf}\p{M}]/gu,
    (c) =>
      c
        .split("")
        .map((unit) => "\\u" + unit.charCodeAt(0).toString(16).padStart(4, "0"))
        .join(""),
  );
}

// Keep source order and row numbers, including superseded observations.
export function sampleRows(data, report) {
  const key = data.events[data.selected].key;
  const decision = report.decisions[data.selected];
  const rows = [];
  data.samples.forEach((s, i) => {
    if (s.key !== key) return;
    const status =
      decision.hit?.row === i ? "selected" : decision.rejected?.row === i ? "rejected" : "other";
    rows.push({ row: i, time: s.time, value: s.value, status });
  });
  return rows;
}

// Render at most six significant fractional digits. Trailing dots mark
// omitted digits, even if the binary64 mean rounds to an integer.
export function formatMean({ sum, known }) {
  const d = BigInt(known);
  if (d === 0n) return null;
  const n = BigInt(sum);
  const magnitude = n < 0n ? -n : n;
  const whole = (n < 0n ? "-" : "") + magnitude / d;
  let r = magnitude % d;
  if (!r) return whole;
  let decimals = "",
    shown = 0;
  while (r && shown < 6) {
    r *= 10n;
    const digit = r / d;
    if (digit || shown) shown++;
    decimals += digit;
    r %= d;
  }
  return whole + "." + decimals + (r ? "…" : "");
}

export function chart(data, report, width) {
  const w = Math.max(250, Math.floor(width));
  const narrow = w < 475;
  const left = narrow ? 46 : 64;
  const right = w - (narrow ? 17 : 38);
  const query = data.events[data.selected];
  const decision = report.decisions[data.selected];
  const visible = (items) => items.map((item, i) => ({ ...item, i })).filter((x) => x.key === query.key);
  const events = visible(data.events);
  const samples = visible(data.samples);
  let lo = BigInt(data.start),
    hi = BigInt(data.stop);
  for (const row of events.concat(samples)) {
    const n = BigInt(row.time);
    if (n < lo) lo = n;
    if (n > hi) hi = n;
  }
  const span = hi - lo;
  const x = (t) => left + (Number(((BigInt(t) - lo) * 1000000n) / span) / 1000000) * (right - left);
  const absolute = lo.toString().length <= 7 && hi.toString().length <= 7;
  const format = (t) => (absolute ? BigInt(t).toString() : "+" + (BigInt(t) - lo).toString());
  const origin = (absolute ? "时间" : "相对 " + lo) + "（" + data.unit + "）";
  const lines = [
    `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${w} 236" role="img" aria-label="事件、采样和有效区间">`,
    '<defs><pattern id="gap" width="8" height="8" patternUnits="userSpaceOnUse" patternTransform="rotate(25)"><rect width="8" height="8" fill="#fbf7f2"/><rect width="3" height="8" fill="#ede1d6"/></pattern></defs>',
  ];
  const text = (a, b, content, cls = "", anchor = "middle") =>
    lines.push(
      `<text x="${a}" y="${b}" text-anchor="${anchor}" class="${cls}">${escapeText(content)}</text>`,
    );
  const count = Math.max(2, Math.floor((right - left) / (absolute ? (narrow ? 72 : 76) : 131)));
  const rough = (span + BigInt(count) - 1n) / BigInt(count);
  const order = 10n ** BigInt(rough.toString().length - 1);
  const step = [1n, 2n, 5n, 10n].map((k) => k * order).find((k) => k >= rough);
  const first = absolute ? lo + ((step - (((lo % step) + step) % step)) % step) : lo;
  for (let t = first; t <= hi; t += step) {
    const pos = x(t);
    lines.push(
      `<line x1="${pos}" y1="27" x2="${pos}" y2="224" stroke="#e1e8e8" stroke-dasharray="3 5"/>`,
    );
    const label = format(t);
    const effective = label.length > 9 ? "+" + Number(t - lo).toExponential(2) : label;
    const space = effective.length * 3.7;
    text(Math.max(left, Math.min(pos, w - space - 1)), 16, effective, "axis");
  }
  for (const [y, name] of [
    [57, "事件"],
    [145, "采样"],
    [211, "有效期"],
  ]) {
    text(0, y + 4, name, "", "start");
    lines.push(
      `<line x1="${left}" y1="${y}" x2="${right}" y2="${y}" stroke="#d6dfe1" stroke-width="1.4"/>`,
    );
  }
  for (const part of report.window.parts) {
    const a = x(part.start),
      b = x(part.stop);
    const val = part.row == null ? null : data.samples[part.row].value;
    const note = `[${part.start}, ${part.stop}) · ${val ?? "缺测"}`;
    lines.push(
      `<rect x="${a}" y="200" width="${Math.max(0, b - a)}" height="22" fill="${val == null ? "url(#gap)" : "#c3e9df"}" stroke="white"><title>${escapeText(note)}</title></rect>`,
    );
    const shown = val ?? "缺测";
    if (b - a > shown.length * 9 + 19) text((a + b) / 2, 215, shown, val == null ? "" : "label");
  }
  const qx = x(query.time);
  const hx = decision.hit ? x(decision.hit.time) : null;
  lines.push(`<line x1="${qx}" y1="28" x2="${qx}" y2="198" stroke="#d4894c" stroke-dasharray="3 4"/>`);
  if (hx !== null) {
    lines.push(
      `<path d="M${qx} 57 C${qx} 106 ${hx} 96 ${hx} 145" fill="none" stroke="#098574" stroke-width="2.5" stroke-linecap="round"/>`,
    );
    const delta = `Δ ${decision.hit.distance} ${data.unit}`;
    const wide = Math.min(right - left, delta.length * 7.6 + 16);
    const mid = Math.max(left + wide / 2, Math.min(right - wide / 2, (hx + qx) / 2));
    if (wide >= delta.length * 7) {
      lines.push(
        `<rect x="${mid - wide / 2}" y="88" width="${wide}" height="24" rx="7" fill="#f0faf6" stroke="#b6ded4"/>`,
      );
      text(mid, 104, delta, "label");
    }
  } else {
    const msg = "未选中采样";
    const middle = (left + right) / 2;
    lines.push(`<rect x="${middle - 48}" y="88" width="96" height="24" rx="7" fill="#fff2e6"/>`);
    text(middle, 104, msg, "selected");
  }
  // Rows that land on the same pixel share a marker. Keep input order
  // within the group, even when distinct timestamps project to one pixel.
  const clusters = new Map();
  for (const event of events) {
    const pixel = Math.round(x(event.time));
    if (!clusters.has(pixel)) clusters.set(pixel, []);
    clusters.get(pixel).push(event);
  }
  const pixels = [...clusters.keys()].sort((a, b) => a - b);
  const markers = pixels.map((pos, i) => {
    const rows = clusters.get(pos);
    const current = rows.findIndex((e) => e.i === data.selected);
    const active = current !== -1;
    const point = rows[active ? current : 0];
    const jump = rows[(current + 1) % rows.length].i;
    const count = rows.length;
    const suffix = count > 1 ? " ×" + count : "";
    const label = "#" + point.i + suffix;
    const title =
      "事件 #" +
      point.i +
      " · " +
      point.time +
      " " +
      data.unit +
      (count > 1 ? " · 重合 " + count + " 条，点击切换至 #" + jump : "");
    // Adjacent hit areas meet at their midpoint and never cover each other.
    const start = i ? Math.max(pos - 12, (pixels[i - 1] + pos) / 2) : pos - 12;
    const end = i + 1 < pixels.length ? Math.min(pos + 12, (pixels[i + 1] + pos) / 2) : pos + 12;
    return { active, pos, jump, row: point.i, label, title, start, end };
  });
  // Paint the active diamond over its neighbors and reserve its label first.
  markers.sort((a, b) => Number(a.active) - Number(b.active));
  for (const { active, pos: a, jump, row, title, start, end } of markers) {
    lines.push(
      `<g data-event="${row}" data-jump="${jump}"><title>${escapeText(title)}</title>
         <circle cx="${a}" cy="57" r="12" pointer-events="none" fill="${active ? "#ffead4" : "transparent"}"/>
         <rect class="point" pointer-events="none" x="${a - 5.5}" y="51.5" width="11" height="11" rx="1.6" transform="rotate(45 ${a} 57)" fill="${active ? "#df731f" : "#96a9ae"}"/>
         <rect x="${start}" y="45" width="${end - start}" height="24" fill="transparent"/></g>`,
    );
  }
  const used = [];
  for (const { active, label, pos: a } of markers.reverse()) {
    const half = label.length * 4 + 3;
    const pos = Math.max(half, Math.min(w - half - 1, a));
    if (used.every(([v, h]) => Math.abs(pos - v) > h + half)) {
      text(pos, 42, label, active ? "selected" : "");
      used.push([pos, half]);
    }
  }
  const groups = new Map();
  for (const sample of samples) {
    const key = BigInt(sample.time).toString();
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(sample);
  }
  const labels = [];
  // A dense cluster may project to a single pixel. Draw the selected
  // group last so the active dot remains visible.
  const selectedTime = decision.hit?.time;
  const layer = ([t]) => Number(t === selectedTime);
  for (const [time, at] of [...groups].sort((a, b) => layer(a) - layer(b))) {
    const chosen = at.find((s) => s.i === decision.hit?.row);
    const point = chosen ?? at[0];
    const a = x(time);
    if (chosen) lines.push(`<circle cx="${a}" cy="145" r="12" fill="#d0efe6"/>`);
    const tip = at.map((s) => `#${s.i} · ${s.value ?? "无读数"}`).join(" / ");
    lines.push(
      `<circle cx="${a}" cy="145" r="${chosen ? 6 : 5}" stroke="#0a8271" fill="${chosen ? "#087568" : "white"}" stroke-width="2"><title>${escapeText(tip)}</title></circle>`,
    );
    const label = "#" + point.i + (at.length > 1 ? " ×" + at.length : "");
    labels.push({ a, label, chosen: !!chosen });
  }
  const occupied = [];
  for (const { a, label, chosen } of labels.sort((a, b) => Number(b.chosen) - Number(a.chosen))) {
    const half = Math.min(47, label.length * 4 + 4);
    const pos = Math.max(half, Math.min(w - half - 1, a));
    if (occupied.every(([v, h]) => Math.abs(pos - v) > h + half)) {
      text(pos, 170, label, chosen ? "label" : "");
      occupied.push([pos, half]);
    }
  }
  if (!groups.size) text((left + right) / 2, 170, "该键没有采样");
  lines.push("</svg>");
  return { svg: lines.join(""), origin };
}
