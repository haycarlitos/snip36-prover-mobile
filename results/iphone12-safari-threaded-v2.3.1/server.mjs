// Serves the bench pages over the browser prover's web/ directory, cross-origin isolated, and
// appends what they POST to /result to a JSON-lines file.
//   node server.mjs /path/to/snip-36-prover-wasm/web /path/to/this/directory out.jsonl
import http from "node:http"; import { readFile, appendFile } from "node:fs/promises"; import path from "node:path";
const [web, extra, out] = process.argv.slice(2).map((p) => path.resolve(p));
const types = { ".wasm": "application/wasm", ".html": "text/html", ".css": "text/css", ".json": "application/json", ".zip": "application/zip" };
http.createServer(async (req, res) => {
  const headers = { "Cross-Origin-Opener-Policy": "same-origin", "Cross-Origin-Embedder-Policy": "require-corp", "Cross-Origin-Resource-Policy": "same-origin", "Cache-Control": "no-store" };
  try {
    const name = decodeURIComponent(new URL(req.url, "http://x").pathname);
    if (req.method === "POST" && name === "/result") {
      // 204 only when the record is on disk; the page shows a record that was not stored.
      try {
        let body = ""; for await (const c of req) { body += c; if (body.length > 1e6) throw Error("too large"); }
        await appendFile(out, JSON.stringify({ at: new Date().toISOString(), ...JSON.parse(body) }) + "\n");
      } catch { res.writeHead(500, headers); return res.end("not stored"); }
      res.writeHead(204, headers); return res.end();
    }
    if (req.method !== "GET") throw Error();
    let body;
    for (const root of [extra, web]) {
      const file = path.resolve(root, "." + (name === "/" ? "/bench.html" : name));
      if (!file.startsWith(root + path.sep)) continue;
      try { body = await readFile(file); break; } catch {}
    }
    if (!body) throw Error();
    res.writeHead(200, { ...headers, "Content-Type": types[path.extname(name === "/" ? "/bench.html" : name)] ?? "text/javascript" }); res.end(body);
  } catch { res.writeHead(404, headers); res.end("Not found"); }
}).listen(8768, "127.0.0.1", () => console.log("http://127.0.0.1:8768"));
