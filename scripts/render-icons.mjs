import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { Resvg } from "@resvg/resvg-js";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");

function render(svgPath, size) {
  const svg = readFileSync(join(root, svgPath), "utf8");
  return new Resvg(svg, { fitTo: { mode: "width", value: size }, background: "rgba(0,0,0,0)" }).render();
}

function isPremultiplied() {
  const probe = '<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"><rect width="1" height="1" fill="#ffffff" fill-opacity="0.5"/></svg>';
  const px = new Resvg(probe).render().pixels;
  return px[0] < 200;
}

function writeTga(outPath, image, premultiplied) {
  const { width, height, pixels } = image;
  const header = Buffer.alloc(18);
  header[2] = 2;
  header.writeUInt16LE(width, 12);
  header.writeUInt16LE(height, 14);
  header[16] = 32;
  header[17] = 0x28;
  const body = Buffer.alloc(width * height * 4);
  for (let i = 0; i < width * height; i++) {
    let r = pixels[i * 4], g = pixels[i * 4 + 1], b = pixels[i * 4 + 2];
    const a = pixels[i * 4 + 3];
    if (premultiplied && a > 0 && a < 255) {
      r = Math.min(255, Math.round((r * 255) / a));
      g = Math.min(255, Math.round((g * 255) / a));
      b = Math.min(255, Math.round((b * 255) / a));
    }
    body[i * 4] = b;
    body[i * 4 + 1] = g;
    body[i * 4 + 2] = r;
    body[i * 4 + 3] = a;
  }
  writeFileSync(join(root, outPath), Buffer.concat([header, body]));
  console.log(`Wrote ${outPath} (${width}x${height})`);
}

function writePng(outPath, image) {
  writeFileSync(join(root, outPath), image.asPng());
  console.log(`Wrote ${outPath}`);
}

const pre = isPremultiplied();
writeTga("GroupLog/GroupLog.tga", render("art/GroupLog-icon.svg", 64), pre);
writeTga("GroupLog/Media/Star.tga", render("art/Star.svg", 32), pre);
writePng("art/GroupLog-icon-64.png", render("art/GroupLog-icon.svg", 64));
writePng("art/GroupLog-icon-256.png", render("art/GroupLog-icon.svg", 256));
