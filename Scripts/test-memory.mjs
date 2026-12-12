import assert from "node:assert/strict";
import {mkdtemp,mkdir,writeFile} from "node:fs/promises";
import {resolve,join} from "node:path";
import install from "../work/guest/opt/pi/browser/memory.mjs";

const state = await mkdtemp(resolve("work/tmp/memory-"));
process.env.PI_CODING_AGENT_DIR = state;
await mkdir(join(state,"memory"));
await writeFile(join(state,"memory","MEMORY.md"),"Prefer local builds for this project.");
await writeFile(join(state,"SOUL.md"),"Be concise and cite test output.");
async function prompt() {
  const handlers = [];
  install({on:(name,fn)=>{if(name==="before_agent_start")handlers.push(fn);},
    registerCommand(){},registerFlag(){},getFlag(){return false;}});
  let systemPrompt = "Pi test";
  for (const handler of handlers) {
    const result = await handler({systemPrompt},{cwd:state,isProjectTrusted:()=>false});
    systemPrompt = result?.systemPrompt ?? systemPrompt;
  }
  return systemPrompt;
}
for(let session=0;session<2;session++) {
  const result=await prompt();
  assert.match(result,/Prefer local builds/);
  assert.match(result,/Be concise/);
}
await writeFile(join(state,"memory-preferences.json"),JSON.stringify({memory:false,persona:false}));
assert.equal(await prompt(),"Pi test");
for (const invalid of ["null","{", "[]", '{"memory":"false"}']) {
  await writeFile(join(state,"memory-preferences.json"),invalid);
  assert.equal(await prompt(),"Pi test");
}
console.log("PASS: upstream persistent memory and persona survive a new session and respect both switches.");
