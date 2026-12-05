// Use a real Pi API provider against a loopback fixture and exercise a complete tool turn.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { startFixture } from "./fixture.mjs";
import { createInterface } from "node:readline";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import path from "node:path";

const installed = path.resolve(process.argv[2] ?? "work/guest/opt/pi");
const cli = path.join(installed, "node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js");
const run = await mkdtemp(path.resolve("work/tmp/pi-rpc-"));
const state = path.join(run, "state");
await mkdir(state);
const fixture = await startFixture();
const {endpoint, customModels} = fixture;
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/TOKEN|API_KEY|CREDENTIAL|PROXY/i.test(key)));
await writeFile(path.join(state,"models.json"),customModels);
await writeFile(path.join(state,"auth.json"),JSON.stringify({fixture:{type:"api_key",key:"test-only"}}));
await writeFile(path.join(state,"settings.json"),JSON.stringify({images:{autoResize:false}}));
// A 12 × 8 JPEG already prepared by the native composer.
const photo = {type:"image",mimeType:"image/jpeg",data:"/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAYEBQYFBAYGBQYHBwYIChAKCgkJChQODwwQFxQYGBcUFhYaHSUfGhsjHBYWICwgIyYnKSopGR8tMC0oMCUoKSj/2wBDAQcHBwoIChMKChMoGhYaKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCj/wAARCAAIAAwDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAT/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFAEBAAAAAAAAAAAAAAAAAAAABv/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/AKQCAZf/2Q=="};
const preload = process.versions.bun ? ["--preload", path.join(installed,"stdio.mjs")] : [];
const child = spawn(process.execPath,[...preload,cli,"--offline","--mode","rpc","--session-dir",path.join(state,"sessions"),"--continue"],
  {cwd:run,env:{...env,PI_CODING_AGENT_DIR:state,DO_NOT_TRACK:"1"}});
let diagnostics = "";
child.stderr.on("data", bytes => { diagnostics = (diagnostics + bytes).slice(-5000); });
const write = obj => child.stdin.write(JSON.stringify(obj) + "\n");
const timeout = setTimeout(() => child.kill(),90000);
try {
  write({type:"get_available_models"});
  let turns = 0, answer = "";
  for await (const line of createInterface({input:child.stdout})) {
    const event = JSON.parse(line);
    assert.notEqual(event.success,false,event.error);
    if (event.command === "get_available_models") {
      assert(event.data.models.some(m => m.provider === "fixture" && m.id === "offline-test"), diagnostics);
      write({type:"set_model",provider:"fixture",modelId:"offline-test"});
    } else if (event.command === "set_model") {
      write({type:"prompt",message:"Write result.txt."});
    } else if (event.type === "message_end" && event.message.role === "assistant") {
      answer = event.message.content.filter(c=>c.type === "text").map(c=>c.text).join("");
    } else if (event.type === "agent_settled") {
      turns++;
      if (turns === 1) {
        assert.equal(fixture.requests(),2);
        assert.equal(await readFile(path.join(run,"result.txt"),"utf8"),"Pi wrote this.");
        write({type:"prompt",message:"",images:[photo]});
      } else if (turns === 2) {
        assert.equal(answer,"Photo received.");
        write({type:"prompt",message:"Caption proof",images:[photo]});
      } else { assert.equal(answer,"Caption and photo received."); break; }
    }
  }
  assert.equal(turns,3,"Pi exited early. " + diagnostics);
  console.log("PASS: upstream Pi selected the model, wrote the file and delivered both an image-only prompt and a captioned image.");
} finally { clearTimeout(timeout); child.kill(); endpoint.close(); }
