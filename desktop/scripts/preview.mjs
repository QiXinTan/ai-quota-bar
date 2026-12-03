import { createServer } from "node:http";
import { readFile } from "node:fs/promises";

const files = new Map([
  ["/", ["index.html", "text/html"]],
  ["/index.html", ["index.html", "text/html"]],
  ["/widget.html", ["widget.html", "text/html"]],
  ["/styles.css", ["styles.css", "text/css"]],
  ...["main", "widget", "model", "demo"].map((name) => ["/" + name + ".mjs", [name + ".mjs", "text/javascript"]]),
]);

createServer(async (request, response) => {
  const asset = files.get(new URL(request.url, "http://localhost").pathname);
  if (!asset) {
    response.writeHead(404).end();
    return;
  }
  try {
    const [path, contentType] = asset;
    const data = await readFile(new URL("../ui/" + path, import.meta.url));
    response.writeHead(200, { "Content-Type": contentType + "; charset=utf-8" }).end(data);
  } catch {
    response.writeHead(500).end();
  }
}).listen(Number(process.env.PORT || 4173), "127.0.0.1", () => {
  console.log("AI Quota Bar demo · http://127.0.0.1:" + (process.env.PORT || 4173));
});
