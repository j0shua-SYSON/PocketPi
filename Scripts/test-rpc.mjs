// Use a real Pi API provider against a loopback fixture and exercise a complete tool turn.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { startFixture } from "./fixture.mjs";
import { createInterface } from "node:readline";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import path from "node:path";

const installed = path.resolve("work/guest/opt/pi");
const cli = path.join(installed, "node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js");
const run = await mkdtemp(path.resolve("work/tmp/pi-rpc-"));
const state = path.join(run, "state");
await mkdir(state);
const fixture = await startFixture();
const {endpoint, customModels} = fixture;
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/TOKEN|API_KEY|CREDENTIAL|PROXY/i.test(key)));
await writeFile(path.join(state,"models.json"),customModels);
await writeFile(path.join(state,"auth.json"),JSON.stringify({fixture:{type:"api_key",key:"test-only"}}));
const preload = process.versions.bun ? ["--preload", path.join(installed,"stdio.mjs")] : [];
const child = spawn(process.execPath,[...preload,cli,"--offline","--mode","rpc","--session-dir",path.join(state,"sessions"),"--continue"],
  {cwd:run,env:{...env,PI_CODING_AGENT_DIR:state,DO_NOT_TRACK:"1"}});
let diagnostics = "";
child.stderr.on("data", bytes => { diagnostics = (diagnostics + bytes).slice(-5000); });
const write = obj => child.stdin.write(JSON.stringify(obj) + "\n");
const timeout = setTimeout(() => child.kill(),90000);
try {
  write({type:"get_available_models"});
  let finished = false;
  for await (const line of createInterface({input:child.stdout})) {
    const event = JSON.parse(line);
    assert.notEqual(event.success,false,event.error);
    if (event.command === "get_available_models") {
      assert(event.data.models.some(m => m.provider === "fixture" && m.id === "offline-test"), diagnostics);
      write({type:"set_model",provider:"fixture",modelId:"offline-test"});
    } else if (event.command === "set_model") {
      write({type:"prompt",message:"Write result.txt."});
    } else if (event.type === "agent_settled") {
      assert.equal(fixture.requests(),2);
      assert.equal(await readFile(path.join(run,"result.txt"),"utf8"),"Pi wrote this.");
      finished = true;
      break;
    }
  }
  assert(finished,"Pi exited early. " + diagnostics);
  console.log("PASS: upstream Pi listed and selected its API model, called its write tool, and completed the turn.");
} finally { clearTimeout(timeout); child.kill(); endpoint.close(); }
