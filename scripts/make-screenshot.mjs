#!/usr/bin/env node
// Draws docs/screenshot.png, the README's picture of Cicero, from the website's hero: the live window
// on its blue wallpaper, as cicero-website's showcase.js builds it, so it shows whatever the website's
// window shows. Update that window first when Cicero's look changes, then run this.
//
//     scripts/make-screenshot.mjs path/to/cicero-website [out.png]
//
// Builds the website into a temporary folder, serves it, and captures the window with some wallpaper
// around it at 2x in headless Chrome (CHROME overrides its path, any Chromium works), in light mode and
// with reduced motion so the window stays on the grid it starts with. Then it rounds the picture's
// corners as the hero's are and, if ImageOptim is installed, compresses the PNG with it.
// Needs Node 22 or newer (its fetch, WebSocket and zlib.crc32) and nothing else.
import { execFileSync, spawn } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { dirname, extname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { crc32, deflateSync, inflateSync } from "node:zlib";

const repo = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const [website, out = join(repo, "docs", "screenshot.png")] = process.argv.slice(2);
if (!website || !existsSync(join(website, "src", "scripts", "showcase.js"))) {
  console.error("Usage: scripts/make-screenshot.mjs path/to/cicero-website [out.png]");
  process.exit(1);
}
const chrome = process.env.CHROME ?? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const work = mkdtempSync(join(tmpdir(), "cicero-screenshot-"));
const wait = (ms) => new Promise((r) => setTimeout(r, ms));

let server, browser;
try {
  const dist = join(work, "dist");
  try {
    execFileSync("npx", ["astro", "build", "--outDir", dist], { cwd: website, stdio: "pipe" });
  } catch (error) {
    process.stderr.write(error.stdout ?? "");
    process.stderr.write(error.stderr ?? "");
    throw new Error("The website didn't build.");
  }

  server = await serve(dist);
  const profile = join(work, "chrome");
  browser = spawn(chrome, ["--headless=new", "--remote-debugging-port=0", `--user-data-dir=${profile}`,
    "--hide-scrollbars", "--no-first-run", "--no-default-browser-check", "about:blank"], { stdio: "ignore" });
  const port = await debuggingPort(profile);

  const { shot, radius } = await capture(port, `http://127.0.0.1:${server.address().port}/`);
  const png = roundCorners(shot, radius * 2);
  writeFileSync(out, png.data);
  console.log(`Wrote ${out}, ${png.width}×${png.height}`);
  await optimize(out);
} finally {
  browser?.kill();
  server?.close();
  await wait(500);
  rmSync(work, { recursive: true, force: true });
}

function serve(root) {
  const types = { ".html": "text/html", ".js": "text/javascript", ".mjs": "text/javascript", ".css": "text/css",
    ".json": "application/json", ".svg": "image/svg+xml", ".png": "image/png", ".jpg": "image/jpeg",
    ".webp": "image/webp", ".ico": "image/x-icon", ".woff2": "font/woff2", ".woff": "font/woff",
    ".ttf": "font/ttf", ".otf": "font/otf", ".txt": "text/plain", ".xml": "application/xml" };
  const server = createServer((request, response) => {
    let path = join(root, decodeURIComponent(new URL(request.url, "http://localhost").pathname));
    if (!path.startsWith(root)) path = root;
    if (existsSync(path) && statSync(path).isDirectory()) path = join(path, "index.html");
    if (!existsSync(path)) return response.writeHead(404).end();
    response.writeHead(200, { "Content-Type": types[extname(path)] ?? "application/octet-stream" });
    response.end(readFileSync(path));
  });
  return new Promise((r) => server.listen(0, "127.0.0.1", () => r(server)));
}

async function debuggingPort(profile) {
  const file = join(profile, "DevToolsActivePort");
  for (let i = 0; i < 100; i++) {
    if (existsSync(file)) {
      const port = readFileSync(file, "utf8").split("\n")[0];
      if (port) return port;
    }
    await wait(100);
  }
  throw new Error(`Chrome didn't start (${chrome}).`);
}

async function capture(port, url) {
  const target = await (await fetch(`http://127.0.0.1:${port}/json/new?about:blank`, { method: "PUT" })).json();
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((r) => ws.addEventListener("open", r, { once: true }));
  let id = 0;
  const pending = new Map();
  const listeners = [];
  ws.addEventListener("message", (event) => {
    const message = JSON.parse(event.data);
    if (message.id && pending.has(message.id)) {
      const { resolve, reject } = pending.get(message.id);
      pending.delete(message.id);
      message.error ? reject(new Error(JSON.stringify(message.error))) : resolve(message.result);
    } else if (message.method) listeners.forEach((listener) => listener(message));
  });
  const send = (method, params = {}) => new Promise((resolve, reject) => {
    pending.set(++id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params }));
  });
  const evaluate = async (expression) => {
    const result = await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
    if (result.exceptionDetails) throw new Error(JSON.stringify(result.exceptionDetails));
    return result.result.value;
  };

  await send("Page.enable");
  await send("Runtime.enable");
  await send("Emulation.setDeviceMetricsOverride", { width: 1440, height: 2400, deviceScaleFactor: 2, mobile: false });
  await send("Emulation.setEmulatedMedia", { features: [
    { name: "prefers-reduced-motion", value: "reduce" },
    { name: "prefers-color-scheme", value: "light" },
  ] });
  const loaded = new Promise((r) => listeners.push((m) => m.method === "Page.loadEventFired" && r()));
  await send("Page.navigate", { url });
  await loaded;
  await evaluate("document.fonts.ready.then(() => new Promise((r) => setTimeout(r, 2500)))");
  const rect = await evaluate(`(() => {
    const style = document.createElement("style");
    style.textContent = "[data-tabs] { visibility: hidden !important; }";
    document.head.append(style);
    const r = document.querySelector("[data-stage]").getBoundingClientRect();
    const radius = parseFloat(getComputedStyle(document.querySelector("[data-hero]")).borderTopLeftRadius);
    const pad = 48;
    return { x: Math.round(r.x + scrollX - pad), y: Math.round(r.y + scrollY - pad),
      width: Math.round(r.width + 2 * pad), height: Math.round(r.height + 2 * pad), radius };
  })()`);
  await wait(500);
  const shot = await send("Page.captureScreenshot", {
    format: "png",
    clip: { x: rect.x, y: rect.y, width: rect.width, height: rect.height, scale: 1 },
    captureBeyondViewport: true,
  });
  ws.close();
  return { shot: Buffer.from(shot.data, "base64"), radius: rect.radius };
}

function roundCorners(png, radius) {
  const chunks = [];
  for (let at = 8; at < png.length;) {
    const length = png.readUInt32BE(at);
    chunks.push({ type: png.toString("latin1", at + 4, at + 8), data: png.subarray(at + 8, at + 8 + length) });
    at += 12 + length;
  }
  const header = chunks.find((c) => c.type === "IHDR").data;
  const width = header.readUInt32BE(0), height = header.readUInt32BE(4);
  const channels = { 2: 3, 6: 4 }[header[9]];
  if (header[8] !== 8 || !channels || header[12] !== 0) throw new Error("Expected an 8-bit RGB or RGBA PNG.");
  const filtered = inflateSync(Buffer.concat(chunks.filter((c) => c.type === "IDAT").map((c) => c.data)));
  const stride = width * channels;

  const pixels = Buffer.alloc(stride * height);
  for (let y = 0; y < height; y++) {
    const filter = filtered[y * (stride + 1)];
    const row = filtered.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
    for (let i = 0; i < stride; i++) {
      const a = i >= channels ? pixels[y * stride + i - channels] : 0;
      const b = y > 0 ? pixels[(y - 1) * stride + i] : 0;
      const c = i >= channels && y > 0 ? pixels[(y - 1) * stride + i - channels] : 0;
      const p = a + b - c, pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
      const predictor = [0, a, b, (a + b) >> 1, pa <= pb && pa <= pc ? a : pb <= pc ? b : c][filter];
      pixels[y * stride + i] = (row[i] + predictor) & 0xff;
    }
  }

  const rows = [];
  for (let y = 0; y < height; y++) {
    const row = Buffer.alloc(1 + width * 4);
    for (let x = 0; x < width; x++) {
      const from = y * stride + x * channels, to = 1 + x * 4;
      pixels.copy(row, to, from, from + 3);
      let alpha = channels === 4 ? pixels[from + 3] : 255;
      const dx = Math.max(radius - x - 0.5, x + 0.5 - (width - radius), 0);
      const dy = Math.max(radius - y - 0.5, y + 0.5 - (height - radius), 0);
      if (dx > 0 && dy > 0) alpha = Math.round(alpha * Math.min(Math.max(radius - Math.hypot(dx, dy) + 0.5, 0), 1));
      row[to + 3] = alpha;
    }
    rows.push(row);
  }
  const roundedHeader = Buffer.from(header);
  roundedHeader[9] = 6;
  const chunk = (type, data) => {
    const length = Buffer.alloc(4), crc = Buffer.alloc(4);
    length.writeUInt32BE(data.length);
    crc.writeUInt32BE(crc32(data, crc32(type)));
    return Buffer.concat([length, Buffer.from(type, "latin1"), data, crc]);
  };
  const data = Buffer.concat([png.subarray(0, 8), chunk("IHDR", roundedHeader),
    chunk("IDAT", deflateSync(Buffer.concat(rows), { level: 9 })), chunk("IEND", Buffer.alloc(0))]);
  return { data, width, height };
}

async function optimize(file) {
  if (!existsSync("/Applications/ImageOptim.app")) {
    console.log("ImageOptim isn't installed; the PNG is left as captured.");
    return;
  }
  const running = () => {
    try { execFileSync("pgrep", ["-x", "ImageOptim"]); return true; } catch { return false; }
  };
  const busy = () => {
    try { execFileSync("pgrep", ["-f", "ImageOptim.app/Contents/.*(pngquant|oxipng|zopfli|advpng|pngcrush|pngout)"]); return true; } catch { return false; }
  };
  const wasRunning = running();
  const before = statSync(file).size;
  execFileSync("open", ["-g", "-a", "ImageOptim", file]);
  let size = -1;
  for (const start = Date.now(); Date.now() - start < 240_000;) {
    await wait(5000);
    const now = statSync(file).size;
    // It may take a while to open. A file it couldn't make smaller stays the same size throughout.
    if (now === size && !busy() && (now !== before || Date.now() - start > 60_000)) break;
    size = now;
  }
  if (!wasRunning) execFileSync("osascript", ["-e", 'quit app "ImageOptim"']);
  console.log(`ImageOptim: ${Math.round(before / 1024)} KB → ${Math.round(statSync(file).size / 1024)} KB`);
}
