import { readFileSync, writeFileSync } from "node:fs";
import { parseArgs } from "node:util";
import { joinIpc } from "./_build/js/release/build/local/tickjoin_arrow/bridge/bridge.js";

const usage = [
  "node align.mjs EVENTS.arrow SAMPLES.arrow RESULT.arrow",
  "  [--direction backward|forward|nearest] [--tolerance TICKS]",
  "  [--strict] [--later] [--status]",
  "Both input files must have key and time columns. RESULT must be new.",
].join("\n");

try {
  const { values, positionals } = parseArgs({
    allowPositionals: true,
    options: {
      direction: { type: "string", default: "backward" },
      tolerance: { type: "string" },
      strict: { type: "boolean" },
      later: { type: "boolean" },
      status: { type: "boolean" },
      help: { type: "boolean", short: "h" },
    },
  });
  if (values.help) {
    console.log(usage);
  } else {
    if (positionals.length !== 3) throw new Error(usage);
    if (values.later && values.direction !== "nearest") {
      throw new Error("--later only applies to --direction nearest");
    }
    if (values.tolerance === "") throw new Error("empty tolerance");
    const [events, samples, output] = positionals;
    const result = joinIpc(
      new Uint8Array(readFileSync(events)),
      new Uint8Array(readFileSync(samples)),
      values.direction,
      values.tolerance ?? "",
      !values.strict,
      !!values.later,
      !!values.status,
    );
    writeFileSync(output, result, { flag: "wx" });
  }
} catch (err) {
  console.error(err.message);
  process.exitCode = 1;
}
