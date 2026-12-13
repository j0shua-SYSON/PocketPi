// Exercise the same CLI flags as ParallelRun against the loopback fixture.
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { mkdir, mkdtemp, readdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { promisify } from "node:util";
import { startFixture } from "./fixture.mjs";

const installed = path.resolve(process.argv[2] ?? "work/guest/opt/pi");
const cli = path.join(installed, "node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js");
const preload = process.versions.bun ? ["--preload", path.join(installed,"stdio.mjs")] : [];
const root = await mkdtemp(path.resolve("work/tmp/pi-parallel-"));
const state = path.join(root,"state");
const sessions = path.join(state,"sessions","parallel");
await mkdir(sessions,{recursive:true});
const fixture = await startFixture();
try {
  await writeFile(path.join(state,"models.json"),fixture.customModels);
  await writeFile(path.join(state,"auth.json"),JSON.stringify({fixture:{type:"api_key",key:"test-only"}}));
  const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/TOKEN|API_KEY|CREDENTIAL|PROXY/i.test(key)));
  env.PI_CODING_AGENT_DIR = state;
  env.DO_NOT_TRACK = "1";
  await Promise.all(["offline-test","preview-2"].map(async model => {
    const id = randomUUID();
    const cwd = path.join(root,model);
    await mkdir(cwd);
    const job = promisify(execFile)(process.execPath,[...preload,cli,"--offline","--print",
      "--session-dir",sessions,"--tools","+grep,+find,+ls","--session-id",id,
      "--provider","fixture","--model",model,"Model identity"],{cwd,env,timeout:60000});
    job.child.stdin.end();
    const {stdout} = await job;
    assert(stdout.includes("Serving " + model));
    const files = (await readdir(sessions)).filter(f => f.endsWith("_" + id + ".jsonl"));
    assert.equal(files.length,1);
    const entries = (await readFile(path.join(sessions,files[0]),"utf8")).trim().split("\n").map(line => JSON.parse(line));
    assert.equal(entries[0].id,id);
    const replies = entries.map(entry => entry.message).filter(msg => msg?.role === "assistant");
    assert(replies.length && replies.every(msg => msg.model === model && msg.usage));
  }));
  console.log("PASS: parallel Pi attempts wrote separate, identifiable usage records.");
} finally {
  fixture.endpoint.close();
}
