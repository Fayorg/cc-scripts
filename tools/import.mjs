#!/usr/bin/env node
// Unpack exports made in-game by export.lua.
//
//   node tools/import.mjs <pastebin code | pastebin URL | export file> [...]
//
// Each computer lands in imports/<id>-<label>/ (git-ignored):
//   files/          the computer's files, byte for byte
//   computer.json   type, screen size, peripherals and their methods
//   scenario.lua    a draft emulator scenario: monitors sized to match, other peripherals as stubs
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const IMPORTS = path.join(ROOT, "imports");

async function readExport(source) {
  if (fs.existsSync(source)) return fs.readFileSync(source, "latin1");
  const code = source.match(/^(?:https?:\/\/pastebin\.com\/(?:raw\/)?)?([A-Za-z0-9]{4,12})$/)?.[1];
  if (!code) throw new Error(`not a file or pastebin code: ${source}`);
  const response = await fetch(`https://pastebin.com/raw/${code}`);
  if (!response.ok) throw new Error(`pastebin ${code}: HTTP ${response.status} (expired or mistyped?)`);
  return Buffer.from(await response.arrayBuffer()).toString("latin1");
}

const slug = (s) => String(s).replace(/[^A-Za-z0-9._-]+/g, "-").replace(/^-+|-+$/g, "");
const asList = (v) => (Array.isArray(v) ? v : []);

// Inverse of CC:Tweaked's monitor sizing (see tools/emu/harness.lua monitorSize).
const monitorBlocks = ({ width, height, scale }) => [
  Math.max(1, Math.min(8, Math.round((width * scale * 6) / 64 + 0.3125))),
  Math.max(1, Math.min(6, Math.round((height * scale * 9) / 64 + 0.3125))),
];

function draftScenario(data) {
  const kind = data.kind === "computer" ? "advanced" : data.kind;
  const lines = [
    `-- Draft generated from computer ${data.id}${data.label ? ` "${data.label}"` : ""}.`,
    "-- Monitors are sized from the real ones; fill in the mocked methods your program calls.",
    "return {",
    `  computer = ${JSON.stringify(kind)},${data.advanced ? "" : " -- note: not an advanced computer"}`,
    "  duration = 3,",
    "  peripherals = {",
  ];
  for (const p of asList(data.peripherals)) {
    const key = /^[A-Za-z_][A-Za-z0-9_]*$/.test(p.name) ? p.name : `[${JSON.stringify(p.name)}]`;
    if (p.monitor) {
      const [bw, bh] = monitorBlocks(p.monitor);
      const colour = p.monitor.color === false ? ", color = false" : "";
      lines.push(`    ${key} = { type = "monitor", blocks = { ${bw}, ${bh} }${colour} }, -- was ${p.monitor.width}x${p.monitor.height} at scale ${p.monitor.scale}`);
    } else {
      const types = asList(p.types);
      const type = types.length === 1 ? JSON.stringify(types[0]) : `{ ${types.map((t) => JSON.stringify(t)).join(", ")} }`;
      lines.push(`    ${key} = {`, `      type = ${type},`, "      methods = {");
      const methods = asList(p.methods).slice().sort();
      for (let i = 0; i < methods.length; i += 6) {
        lines.push(`        -- ${methods.slice(i, i + 6).join(", ")}`);
      }
      lines.push("      },", "    },");
    }
  }
  lines.push("  },", "}", "");
  return lines.join("\n");
}

// One-line summaries of what export.lua found inside peripherals (full data is in computer.json).
function describeInventory(inv) {
  if (inv.error) return `contents unreadable: ${inv.error}`;
  const items = asList(inv.items);
  const total = items.reduce((sum, item) => sum + (item.count || 0), 0);
  const names = [...new Set(items.map((item) => item.displayName || item.name))];
  const shown = names.slice(0, 4).join(", ") + (names.length > 4 ? `, +${names.length - 4} more` : "");
  return `${items.length} stacks (${total} items) in ${inv.size ?? "?"} slots${shown ? `: ${shown}` : ""}`;
}

function describeBlockReader(reader) {
  if (reader.error) return `block reader failed: ${reader.error}`;
  if (!reader.data) return `faces ${reader.block ?? "nothing"} (no block entity data)`;
  return `faces ${reader.block}, ${Math.ceil(JSON.stringify(reader.data).length / 1024)} KB of NBT in computer.json`;
}

async function importOne(source) {
  const data = JSON.parse(await readExport(source));
  if (data.format !== "cc-scripts-export/1") throw new Error(`${source}: not an export from export.lua`);
  const dir = path.join(IMPORTS, slug(`${data.id}${data.label ? "-" + data.label : ""}`));
  fs.rmSync(dir, { recursive: true, force: true });
  fs.mkdirSync(dir, { recursive: true });

  const files = Object.entries(data.files && typeof data.files === "object" ? data.files : {});
  for (const [file, contents] of files) {
    const target = path.join(dir, "files", file);
    if (!target.startsWith(path.join(dir, "files") + path.sep)) throw new Error(`unsafe path in export: ${file}`);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, Buffer.from(contents, "latin1"));
  }
  const { files: _omit, ...info } = data;
  fs.writeFileSync(path.join(dir, "computer.json"), JSON.stringify(info, null, 2) + "\n");
  fs.writeFileSync(path.join(dir, "scenario.lua"), draftScenario(data));

  const label = data.label ? ` "${data.label}"` : "";
  console.log(`✓ computer ${data.id}${label} (${data.kind}${data.advanced ? ", advanced" : ""}) → ${path.relative(ROOT, dir)}/`);
  console.log(`    ${files.length} files: ${files.map(([f]) => f).sort().join(", ") || "(none)"}`);
  for (const p of asList(data.peripherals)) {
    const extra = p.monitor ? ` ${p.monitor.width}x${p.monitor.height} @${p.monitor.scale} ≈ ${monitorBlocks(p.monitor).join("x")} blocks` : "";
    console.log(`    ${p.name}: ${asList(p.types).join(", ")}${extra}`);
    if (p.inventory) console.log(`      ${describeInventory(p.inventory)}`);
    if (p.blockReader) console.log(`      ${describeBlockReader(p.blockReader)}`);
  }
  for (const s of asList(data.skipped)) console.log(`    skipped in-game: ${s}`);
}

const sources = process.argv.slice(2);
if (sources.length === 0) {
  console.error("usage: node tools/import.mjs <pastebin code | URL | export file> [...]");
  process.exit(2);
}
let failed = false;
for (const source of sources) {
  try {
    await importOne(source);
  } catch (err) {
    console.error(`✗ ${err.message}`);
    failed = true;
  }
}
process.exit(failed ? 1 : 0);
