// The relay sockets of one couple process. Foundation's WebSocket task on Linux busy-polls libcurl and
// spends most of a core per open socket, so the Swift client hands its sockets to this process instead.
// Frames are sealed and opened in Swift; this only carries text. One JSON line per command on stdin:
// {"op":"open","id","url","ticket"}, {"op":"send","id","text"} and {"op":"close","id"}. Out on stdout:
// {"id","text"} per received message and {"id","closed":true,"err"?} once a socket ends.
import { createInterface } from "node:readline";
import { createRequire } from "node:module";

const require = createRequire(new URL("../../backend/package.json", import.meta.url));
const WebSocket = require("ws");

const sockets = new Map();
const reply = (row) => process.stdout.write(JSON.stringify(row) + "\n");

function open({ id, url, ticket }) {
  const socket = new WebSocket(url, { headers: { Authorization: `Bearer ${ticket}` }, maxPayload: 4 * 1024 * 1024 + 64 * 1024 });
  const entry = { socket, queue: [], ended: false };
  sockets.set(id, entry);
  const end = (err) => {
    if (entry.ended) return;
    entry.ended = true;
    sockets.delete(id);
    reply(err ? { id, closed: true, err } : { id, closed: true });
  };
  socket.on("open", () => {
    for (const text of entry.queue) socket.send(text);
    entry.queue = [];
  });
  socket.on("message", (data, binary) => {
    if (!binary) reply({ id, text: data.toString() });
  });
  socket.on("unexpected-response", (_request, response) => end(`upgrade ${response.statusCode}`));
  socket.on("error", (error) => end(error.code ?? "socket error"));
  socket.on("close", (code) => end(code === 1000 || code === 1005 ? undefined : `close ${code}`));
}

createInterface({ input: process.stdin }).on("line", (line) => {
  const command = JSON.parse(line);
  const entry = sockets.get(command.id);
  if (command.op === "open") open(command);
  else if (command.op === "send" && entry) {
    if (entry.socket.readyState === WebSocket.OPEN) entry.socket.send(command.text);
    else entry.queue.push(command.text);
  } else if (command.op === "send") reply({ id: command.id, closed: true, err: "not open" });
  else if (command.op === "close" && entry) {
    entry.ended = true;
    sockets.delete(command.id);
    entry.socket.close(1000);
  }
}).on("close", () => process.exit(0));
