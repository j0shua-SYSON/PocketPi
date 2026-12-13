// Real Pi, device inference simulated at the Swift boundary. No keys or model download.
import assert from "node:assert/strict";
import {copyFile, mkdir, mkdtemp, readFile, readdir, rename, writeFile} from "node:fs/promises";
import {setTimeout as delay} from "node:timers/promises";
import path from "node:path";
import {spawn} from "node:child_process";

const pi = path.resolve(process.argv[2] || "work/guest/opt/pi");
const cli = path.join(pi,"node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js");
const root = await mkdtemp(path.resolve("work/tmp/local-pi-"));
const state = path.join(root,"state"), ipc = path.join(state,"browser-ipc");
await mkdir(ipc,{recursive:true});
await writeFile(path.join(root,"proof.txt"),"Read through Pi.");
await writeFile(path.join(ipc,"local.json"),JSON.stringify([{id:"fixture",name:"Device model",tools:true}]));
await writeFile(path.join(ipc,"epoch"),"test-id");
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/TOKEN|API_KEY|CREDENTIAL|PROXY/i.test(key)));
const preload = process.versions.bun ? ["--preload",path.join(pi,"stdio.mjs")] : [];
// Mirror /opt/pi/browser, next to Pi's installed node_modules.
const ext = await mkdtemp(path.join(pi,"pocketpi-test-"));
for (const name of ["pi","commands","checkpoints","local"]) {
  await copyFile(path.resolve("Browser",name+".mjs"),path.join(ext,name+".mjs"));
}
const child = spawn(process.execPath,[...preload,cli,"--offline","--print","-e",path.join(ext,"pi.mjs"),
  "--session-dir",path.join(state,"sessions"),"--provider","pocketpi-mlx","--model","fixture","Read proof.txt."],
  {cwd:root,env:{...env,PI_CODING_AGENT_DIR:state,POCKETPI_BROWSER_DIR:ipc,DO_NOT_TRACK:"1"}});
child.stdin.end();
let stdout = "", stderr = "", finished = false, count = 0;
child.stdout.on("data",d=>{ stdout+=d; });
child.stderr.on("data",d=>{ stderr+=d; });
const exit = new Promise(resolve=>child.on("close",code=>{ finished=true; resolve(code); }));
const deadline = Date.now()+60000;
try {
  while (!finished && Date.now()<deadline) {
    const names = await readdir(ipc);
    for (const name of names.filter(n=>n.endsWith(".inference"))) {
      const base = path.join(ipc,name.slice(0,-10));
      if (names.includes(path.basename(base)+".reply")) continue;
      const {epoch,tool,args} = JSON.parse(await readFile(base+".inference","utf8"));
      assert.equal(epoch,"test-id");
      assert.equal(tool,"local_inference");
      assert.equal(args.id,"fixture");
      assert(args.tools.some(t=>t.function.name==="read"));
      assert(args.messages.some(m=>m.role==="user" && m.content.includes("Read proof.txt.")));
      const first = count++ === 0;
      if (!first) {
        assert.equal(count,2);
        assert(args.messages.some(m=>m.role==="tool" && m.content.includes("Read through Pi.")));
        assert(args.messages.some(m=>m.role==="assistant" && m.tool_calls[0].function.name==="read"));
        await writeFile(base+".partial",JSON.stringify({text:"On device"}));
        await delay(200);
      }
      await writeFile(base+".staged",JSON.stringify({done:true,input:12,output:4,text:first?"":"On device works.",
        calls:first?[{function:{name:"read",arguments:{path:"proof.txt"}}}]:[]}));
      await rename(base+".staged",base+".reply");
    }
    await delay(40);
  }
  assert(finished,"Pi timed out. "+stderr+stdout);
  assert.equal(await exit,0,stderr);
  assert.equal(count,2,stderr);
  assert(stdout.includes("On device works."),stdout);
  const file = (await readdir(path.join(state,"sessions"))).find(f=>f.endsWith(".jsonl"));
  const turns = (await readFile(path.join(state,"sessions",file),"utf8")).trim().split("\n")
    .map(l=>JSON.parse(l).message).filter(m=>m?.role==="assistant");
  assert.deepEqual(turns.map(t=>t.stopReason),["toolUse","stop"]);
  assert(turns.every(m=>m.provider==="pocketpi-mlx" && m.usage.totalTokens===16 && m.usage.cost.total===0));
  console.log("PASS: upstream Pi consumed a local tool call, file result, incremental reply and token usage.");
} finally { if (!finished) child.kill(); }
