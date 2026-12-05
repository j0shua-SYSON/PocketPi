import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { randomUUID, createHash } from "node:crypto";
import { mkdir, mkdtemp, readFile, writeFile } from "node:fs/promises";
import { createInterface } from "node:readline";
import path from "node:path";
import { pathToFileURL } from "node:url";

const installation = path.resolve(process.argv[2] || "work/guest/opt/pi");
const run = await mkdtemp(path.resolve("work/tmp/pi-login-"));
const state = path.join(run,"state");
await mkdir(state);
const stub = path.join(run,"provider.mjs");
await writeFile(stub,[
  'import {writeFile} from "node:fs/promises";',
  'globalThis.fetch = async (url,options) => {',
  '  if (String(url) === "https://openrouter.ai/api/v1/auth/keys") {',
  '    const {code,code_verifier,code_challenge_method} = JSON.parse(options.body);',
  '    if (code !== "fixture-callback" || code_challenge_method !== "S256") throw Error("Invalid exchange");',
  '    await writeFile("verifier",code_verifier);',
  '    return Response.json({key:"fixture-only-access"});',
  '  }',
  '  return new Response(null,{status:503});',
  '};'
].join("\n"));
const env = Object.fromEntries(Object.entries(process.env).filter(([key])=>!/TOKEN|API_KEY|CREDENTIAL|PROXY/i.test(key)));
async function exercise(provider,handle) {
  const attempt = randomUUID();
  const preload = process.versions.bun ? ["--preload",path.join(installation,"stdio.mjs"),"--preload",stub] : ["--import",pathToFileURL(stub).href];
  const child = spawn(process.execPath,[...preload,path.join(installation,"browser/login.mjs")],
    {cwd:run,env:{...env,HOME:run,USERPROFILE:run,PI_CODING_AGENT_DIR:state,PI_OFFLINE:"1",DO_NOT_TRACK:"1"}});
  const exited = new Promise(resolve=>child.once("close",resolve));
  const send = msg => child.stdin.write(JSON.stringify({...msg,attempt})+"\n");
  const timeout = setTimeout(()=>child.kill(),45000);
  let outcome;
  try {
    send({type:"begin",provider});
    for await (const line of createInterface({input:child.stdout})) {
      assert(!line.includes("fixture-only-access"));
      const frame = JSON.parse(line);
      assert.equal(frame.type,"pocketpi_login");
      assert.equal(frame.attempt,attempt);
      await handle(frame,send);
      if (frame.outcome) outcome = frame.outcome;
    }
    assert.equal(await exited,0);
    return outcome;
  } finally { clearTimeout(timeout); child.kill(); }
}

let domain = false;
assert.equal(await exercise("github-copilot",(frame,send)=>{
  if (frame.prompt) {
    assert.equal(frame.prompt.type,"text");
    assert.match(frame.prompt.message,/Enterprise/);
    domain = true;
    send({type:"cancel"});
  }
}),"cancelled");
assert(domain);
let challenge;
assert.equal(await exercise("openrouter",(frame,send)=>{
  if (frame.event?.type === "auth_url") {
    const url = new URL(frame.event.url);
    assert.equal(url.origin,"https://openrouter.ai");
    challenge = url.searchParams.get("code_challenge");
    assert.equal(url.searchParams.get("code_challenge_method"),"S256");
  }
  if (frame.prompt?.type === "manual_code") send({type:"answer",id:frame.prompt.id,value:"fixture-callback"});
}),"connected");
const credential = JSON.parse(await readFile(path.join(state,"auth.json"),"utf8"));
assert.deepEqual(Object.keys(credential),["openrouter"]);
assert.equal(credential.openrouter.type,"oauth");
assert.equal(credential.openrouter.access,"fixture-only-access");
assert.equal(createHash("sha256").update(await readFile(path.join(run,"verifier"))).digest("base64url"),challenge);
let received = false;
assert.equal(await exercise("openrouter",async frame=>{
  if (frame.event?.type !== "auth_url") return;
  const callback = new URL(new URL(frame.event.url).searchParams.get("callback_url"));
  assert.equal(callback.hostname,"127.0.0.1");
  assert.equal(callback.protocol,"http:");
  callback.searchParams.set("code","fixture-callback");
  const response = await fetch(callback,{signal:AbortSignal.timeout(5000)});
  assert.equal(response.status,200);
  await response.text();
  received = true;
}),"connected");
assert(received);
console.log("PASS Pi OAuth prompts, cancellation, manual and browser PKCE callbacks, and credential persistence.");
