import { cp, readFile, writeFile } from "node:fs/promises";

const mobile = new URL("./", import.meta.url);
const source = new URL("../server/static/", mobile);
const target = new URL("www/", mobile);
await cp(source, target, { recursive: true });
await cp(new URL("src/", mobile), new URL("mobile/", target), { recursive: true });
await cp(new URL("node_modules/@capacitor/core/dist/index.js", mobile), new URL("mobile/capacitor.js", target));
await cp(new URL("node_modules/@capacitor/core/LICENSE", mobile), new URL("mobile/capacitor.LICENSE.txt", target));

const version = (await readFile(new URL("../VERSION", mobile), "utf8")).trim();
await writeFile(new URL("mobile/version.js", target), `export const version = ${JSON.stringify(version)};\n`);

const html = await readFile(new URL("index.html", source), "utf8");
await writeFile(new URL("index.html", target), html.replace("</head>", [
  '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">',
  '<meta http-equiv="Content-Security-Policy" content="default-src \'self\'; script-src \'self\'; style-src \'self\' \'unsafe-inline\'; img-src \'self\' https: data:; media-src \'self\' https: blob:; connect-src \'self\' https:; worker-src \'self\' blob:; object-src \'none\'; base-uri \'none\'">',
  '<link rel="stylesheet" href="/mobile/mobile.css">',
  "</head>",
].join("\n")).replace('<script src="/app.js" defer></script>',
  '<script src="/mobile/mobile.js" type="module"></script>'));
