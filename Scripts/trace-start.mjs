// Installed only in the simulator test container to diagnose Pi initialization.
import fs from "node:fs";
const note = value => fs.appendFileSync("/state/trace.log", String(value) + "\n");
note("Bun " + Bun.version + " starting Pi from " + process.cwd());
process.on("uncaughtExceptionMonitor", error => note(error.stack || error));
process.on("exit", code => note("Exit event " + code));
const exit = process.exit.bind(process);
process.exit = code => { note(new Error("process.exit(" + code + ")").stack); return exit(code); };
for (const [name, stream] of [["stdout",process.stdout], ["stderr",process.stderr]]) {
  stream.on("error", error => note(name + " error: " + error));
}
