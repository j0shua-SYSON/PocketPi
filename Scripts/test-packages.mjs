import assert from "node:assert/strict";
import { execFile, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { once } from "node:events";
import { mkdir, mkdtemp, readFile, readdir, writeFile } from "node:fs/promises";
import path from "node:path";
import { createInterface } from "node:readline";
import { promisify } from "node:util";
import { startFixture } from "./fixture.mjs";

assert(process.versions.bun,"Run with the project's portable Bun executable.");
const installation = path.resolve(process.argv[2] ?? "work/guest/opt/pi");
const cli = path.join(installation,"node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js");
const args = ["--preload",path.join(installation,"stdio.mjs"),cli];
const run = await mkdtemp(path.resolve("work/tmp/pi-packages-"));
const state = path.join(run,"state");
const profile = path.join(run,"profile");
const cache = path.join(run,"cache");
const temp = path.join(run,"temp");
await Promise.all([state,profile,cache,temp].map(dir=>mkdir(dir)));
const {endpoint,customModels} = await startFixture();
const registry = "http://127.0.0.1:" + endpoint.address().port + "/";
const name = "pocketpi-fixture-package", version = "1.2.3", source = "npm:"+name+"@"+version;
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/TOKEN|API_KEY|CREDENTIAL|PROXY|^NPM_CONFIG_|^BUN_CONFIG_|^PATH$/i.test(key)));
Object.assign(env,{
  PATH:path.dirname(process.execPath)+path.delimiter+process.env.PATH,
  HOME:profile,USERPROFILE:profile,APPDATA:profile,LOCALAPPDATA:profile,
  TMP:temp,TEMP:temp,TMPDIR:temp,XDG_CACHE_HOME:cache,BUN_INSTALL_CACHE_DIR:path.join(cache,"bun"),
  BUN_INSTALL:path.join(profile,"bun"),JITI_FS_CACHE:path.join(cache,"jiti"),
  NPM_CONFIG_REGISTRY:registry,NPM_CONFIG_CACHE:path.join(cache,"npm"),
  PI_CODING_AGENT_DIR:state,PI_OFFLINE:"1",DO_NOT_TRACK:"1"
});
const opts = {cwd:run,env,timeout:90000,maxBuffer:1024*1024};
const pi = (...command)=>promisify(execFile)(process.execPath,[...args,...command],opts);
const settings = async()=>JSON.parse(await readFile(path.join(state,"settings.json"),"utf8"));

async function commands() {
  const child = spawn(process.execPath,[...args,"--offline","--mode","rpc","--session-dir",path.join(state,"sessions")],{cwd:run,env});
  const done = once(child,"exit");
  const timer = setTimeout(()=>child.kill(),90000);
  let diagnostics = "";
  child.stderr.on("data",bytes=>{ diagnostics = (diagnostics+bytes).slice(-2000); });
  try {
    child.stdin.write(JSON.stringify({type:"get_commands",id:"package-check"})+"\n");
    for await (const line of createInterface({input:child.stdout})) {
      const value = JSON.parse(line);
      if (value.id === "package-check") {
        assert.equal(value.success,true,value.error);
        return value.data.commands;
      }
    }
    throw new Error("Pi stopped before get_commands: "+diagnostics);
  } finally {
    clearTimeout(timer);
    child.kill();
    await done;
  }
}

try {
  await writeFile(path.join(state,"models.json"),customModels);
  await writeFile(path.join(state,"auth.json"),JSON.stringify({fixture:{type:"api_key",key:"test-only"}}));
  await writeFile(path.join(state,"settings.json"),JSON.stringify({npmCommand:["bun"]}));
  const search = await (await fetch(registry+"-/v1/search?text=keywords:pi-package+"+name)).json();
  assert.deepEqual(search.objects.map(item=>item.package.name),[name]);
  assert.equal((await (await fetch(registry+"-/v1/search?text=unrelated")).json()).total,0);
  const malformed = await (await fetch(registry+"-/v1/search?text=malformed-release")).json();
  assert.equal(malformed.objects[0].package.version,"1.2.3@invalid");
  const metadata = await (await fetch(registry+name)).json();
  assert.equal(metadata["dist-tags"].latest,version);
  const release = metadata.versions[version];
  assert.deepEqual(release.pi.prompts,["./prompts"]);
  const tarball = await (await fetch(release.dist.tarball)).arrayBuffer();
  assert.equal(release.dist.integrity,"sha512-"+createHash("sha512").update(Buffer.from(tarball)).digest("base64"));
  assert.equal((await fetch(registry+"pocketpi-fixture-missing")).status,404);
  assert(!(await commands()).some(command=>command.name === "package-proof"));

  await pi("install",source);
  assert((await settings()).packages.includes(source));
  const installed = JSON.parse(await readFile(path.join(state,"npm","node_modules",name,"package.json"),"utf8"));
  assert.equal(installed.version,version);
  assert((await commands()).some(command=>command.name === "package-proof" && command.source === "prompt"));
  await pi("remove",source);
  assert(!(await settings()).packages?.includes(source));
  assert(!(await commands()).some(command=>command.name === "package-proof"));

  // Pi/Bun versions can accept an extra @ in a release. The app validates before
  // invocation. Exercise the raw CLI here and make sure its state can be recovered.
  const malformedSource = "npm:"+name+"@"+malformed.objects[0].package.version;
  try {
    await pi("install",malformedSource);
  } catch (error) {
    assert.equal(typeof error.code,"number",String(error));
  }
  if ((await settings()).packages?.includes(malformedSource)) {
    await pi("remove",malformedSource);
    console.log("Upstream accepted a malformed release; native version validation is required.");
  }
  await assert.rejects(pi("install","npm:pocketpi-fixture-missing@1.2.3"));
  assert(!(await settings()).packages?.length);
  assert(!(await commands()).some(command=>command.name === "package-proof"));
  assert(!(await readdir(profile,{recursive:true})).some(entry=>entry.split(path.sep).includes(name)));
  console.log("PASS: registry search, malformed metadata and integrity; Pi installed inside its agent state, discovered package-proof, removed it and rejected a missing package.");
} finally { endpoint.close(); }
