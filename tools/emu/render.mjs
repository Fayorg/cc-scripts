// Renders a screen capture written by harness.lua into snapshot.png + screens.txt.
//
//   node tools/emu/render.mjs <screens.json> <term_font.png> [--scale N]
//
// Output files are written next to screens.json.
import fs from "node:fs";
import path from "node:path";
import { decodePNG, encodePNG } from "./png.mjs";

const args = process.argv.slice(2);
const scaleIdx = args.indexOf("--scale");
const S = scaleIdx >= 0 ? Math.max(1, parseInt(args.splice(scaleIdx, 2)[1], 10) || 2) : 2;
const [jsonPath, fontPath] = args;
if (!jsonPath || !fontPath) {
  console.error("usage: render.mjs <screens.json> <term_font.png> [--scale N]");
  process.exit(2);
}

const capture = JSON.parse(fs.readFileSync(jsonPath, "utf8"));
const font = decodePNG(fs.readFileSync(fontPath));
const outDir = path.dirname(jsonPath);

// CC font: 16x16 grid of 8x11 cells, each glyph is 6x9 at offset (1,1).
const GW = 6, GH = 9;
const glyphOn = (code, gx, gy) => {
  const x = 1 + (code % 16) * 8 + gx;
  const y = 1 + Math.floor(code / 16) * 11 + gy;
  return font.rgba[(y * font.width + x) * 4 + 3] > 127;
};

// ---- canvas -------------------------------------------------------------------
class Canvas {
  constructor(w, h, bg) {
    this.w = w;
    this.h = h;
    this.px = new Uint8Array(w * h * 3);
    this.fill(0, 0, w, h, bg);
  }
  fill(x, y, w, h, [r, g, b]) {
    for (let yy = Math.max(0, y); yy < Math.min(this.h, y + h); yy++) {
      for (let xx = Math.max(0, x); xx < Math.min(this.w, x + w); xx++) {
        const o = (yy * this.w + xx) * 3;
        this.px[o] = r; this.px[o + 1] = g; this.px[o + 2] = b;
      }
    }
  }
  // Draw one character cell at pixel position (x, y) with pixel scale s.
  glyph(x, y, code, fg, bg, s) {
    if (bg) this.fill(x, y, GW * s, GH * s, bg);
    for (let gy = 0; gy < GH; gy++) {
      for (let gx = 0; gx < GW; gx++) {
        if (glyphOn(code, gx, gy)) this.fill(x + gx * s, y + gy * s, s, s, fg);
      }
    }
  }
  text(x, y, str, fg, s) {
    for (let i = 0; i < str.length; i++) this.glyph(x + i * GW * s, y, str.charCodeAt(i) & 0xff, fg, null, s);
  }
}

// ---- per-screen rendering -------------------------------------------------------
const toRGB = (screen) =>
  screen.palette.map(([r, g, b]) => {
    let rgb = [r, g, b].map((v) => Math.round(Math.min(1, Math.max(0, v)) * 255));
    if (screen.color === false) {
      const grey = Math.round((rgb[0] + rgb[1] + rgb[2]) / 3);
      rgb = [grey, grey, grey];
    }
    return rgb;
  });
const hexIndex = (ch) => {
  const n = parseInt(ch, 16);
  return Number.isNaN(n) ? 0 : n;
};

const MARGIN = 2; // terminal margin in font pixels, like CC's GUI
const FRAME = 3 * S; // bezel thickness in output pixels
const LABEL_GAP = 4 * S;
const SECTION_GAP = 10 * S;
const PAGE_PAD = 8 * S;
const LABEL_SCALE = S;
const BG = [30, 30, 34];
const LABEL = [190, 190, 200];
const BEZEL = { computer: [198, 168, 70], monitor: [200, 200, 205] };

function labelFor(screen) {
  if (screen.kind === "monitor") {
    const [bw, bh] = screen.blocks;
    return `monitor "${screen.name}"  ${bw}x${bh} blocks, scale ${screen.scale}, ${screen.width}x${screen.height} chars`;
  }
  return `${screen.preset || "computer"}  ${screen.width}x${screen.height}`;
}

function screenSize(screen) {
  const w = (screen.width * GW + MARGIN * 2) * S + FRAME * 2;
  const h = (screen.height * GH + MARGIN * 2) * S + FRAME * 2;
  return { w, h };
}

function drawScreen(canvas, screen, ox, oy) {
  const rgb = toRGB(screen);
  const { w, h } = screenSize(screen);
  canvas.fill(ox, oy, w, h, BEZEL[screen.kind] || BEZEL.computer);
  const ix = ox + FRAME, iy = oy + FRAME;
  // Margin takes the colour of the nearest edge cell, as in CC's renderer; black is a fine approximation.
  canvas.fill(ix, iy, w - FRAME * 2, h - FRAME * 2, rgb[15]);
  const cx = ix + MARGIN * S, cy = iy + MARGIN * S;
  screen.lines.forEach((line, y) => {
    for (let x = 0; x < screen.width; x++) {
      const code = (line.text.charCodeAt(x) || 32) & 0xff;
      canvas.glyph(cx + x * GW * S, cy + y * GH * S, code, rgb[hexIndex(line.fg[x])], rgb[hexIndex(line.bg[x])], S);
    }
  });
  const c = screen.cursor;
  if (c && c.blink && c.x >= 1 && c.y >= 1 && c.x <= screen.width && c.y <= screen.height) {
    canvas.glyph(cx + (c.x - 1) * GW * S, cy + (c.y - 1) * GH * S, 95, rgb[hexIndex(c.fg || "0")], null, S);
  }
}

// ---- layout: screens stacked vertically, each with a label ---------------------
const screens = capture.screens || [];
const labelH = GH * LABEL_SCALE;
let pageW = 0, pageH = PAGE_PAD;
const title = `${capture.package} / ${capture.scenario}  (${capture.mode}, ${capture.elapsed ?? "?"}s)`;
pageW = Math.max(pageW, title.length * GW * LABEL_SCALE);
pageH += labelH + SECTION_GAP;
for (const s of screens) {
  const { w, h } = screenSize(s);
  pageW = Math.max(pageW, w, labelFor(s).length * GW * LABEL_SCALE);
  pageH += labelH + LABEL_GAP + h + SECTION_GAP;
}
pageW += PAGE_PAD * 2;
pageH += PAGE_PAD - SECTION_GAP;

const canvas = new Canvas(pageW, pageH, BG);
let y = PAGE_PAD;
canvas.text(PAGE_PAD, y, title, capture.error ? [235, 90, 90] : [240, 240, 240], LABEL_SCALE);
y += labelH + SECTION_GAP;
for (const s of screens) {
  canvas.text(PAGE_PAD, y, labelFor(s), LABEL, LABEL_SCALE);
  y += labelH + LABEL_GAP;
  drawScreen(canvas, s, PAGE_PAD, y);
  y += screenSize(s).h + SECTION_GAP;
}
fs.writeFileSync(path.join(outDir, "snapshot.png"), encodePNG(canvas.w, canvas.h, canvas.px));

// ---- plain-text dump --------------------------------------------------------------
// CC's charset: 0x20-0x7E ASCII, 0x80-0x9F 2x3 "teletext" blocks, 0xA0-0xFF Latin-1.
const toUnicode = (code) => {
  if (code >= 32 && code < 127) return String.fromCharCode(code);
  if (code >= 0xa0) return String.fromCharCode(code);
  if (code >= 0x80 && code <= 0x9f) return code === 0x80 ? " " : "▒";
  return code === 0 ? " " : "·";
};
const out = [title];
if (capture.error) out.push(`ERROR: ${capture.error}`);
for (const s of screens) {
  out.push("", `== ${labelFor(s)} ==`, "+" + "-".repeat(s.width) + "+");
  for (const line of s.lines) {
    let row = "";
    for (let x = 0; x < s.width; x++) row += toUnicode((line.text.charCodeAt(x) || 32) & 0xff);
    out.push("|" + row + "|");
  }
  out.push("+" + "-".repeat(s.width) + "+");
}
fs.writeFileSync(path.join(outDir, "screens.txt"), out.join("\n") + "\n");
