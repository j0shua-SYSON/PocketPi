// Exercise the shipped CLI, registered extension, actual Pi provider and file tool.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createServer } from "node:http";
import { createInterface } from "node:readline";
import { mkdir, mkdtemp, readFile, readdir, rename, writeFile } from "node:fs/promises";
import path from "node:path";
import { once } from "node:events";

const installed = path.resolve("work/guest/opt/pi");
const cli = path.join(installed, "node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js");
const extension = path.join(installed, "foundation.mjs");
const run = await mkdtemp(path.resolve("work/tmp/pi-rpc-"));
const state = path.join(run, "state");
await mkdir(state);
const bridge = path.join(run, "bridge");
await mkdir(bridge);
let requests = 0;
const endpoint = createServer(async (req, res) => {
  let raw = "";
  for await (const bytes of req) raw += bytes;
  const body = JSON.parse(raw);
  assert.equal(req.url, "/v1/chat/completions");
  assert.equal(req.headers.authorization, "Bearer test-only");
  assert.equal(body.model, "offline-test");
  assert(body.tools.some(tool => tool.function.name === "write"));
  requests++;
  const useTool = requests === 1;
  if (!useTool) assert(body.messages.some(m => m.role === "tool"));
  const delta = useTool ? {role:"assistant",tool_calls:[{index:0,id:"file1",type:"function",
    function:{name:"write",arguments:JSON.stringify({path:"result.txt",content:"Pi wrote this."})}}]}
    : {role:"assistant",content:"Finished."};
  res.writeHead(200, {"Content-Type":"text/event-stream"});
  for (const [d, finish] of [[delta,null],[{},useTool ? "tool_calls" : "stop"]]) {
    res.write("data: " + JSON.stringify({id:"fixture",object:"chat.completion.chunk",model:body.model,
      choices:[{index:0,delta:d,finish_reason:finish}]}) + "\n\n");
  }
  res.end("data: [DONE]\n\n");
});
endpoint.listen(0, "127.0.0.1");
await once(endpoint,"listening");
const customModels = JSON.stringify({providers:{fixture:{
  baseUrl:"http://127.0.0.1:" + endpoint.address().port + "/v1",api:"openai-completions",authHeader:true,
  models:[{id:"offline-test",reasoning:false,input:["text"]}]}}});
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/TOKEN|API_KEY|CREDENTIAL|PROXY/i.test(key)));
const child = spawn(process.execPath,[cli,"--offline","--mode","rpc","--no-session","-e",extension,
  "--provider","apple","--model","system"], {cwd:run,env:{...env,PI_CODING_AGENT_DIR:state,POCKETPI_BRIDGE_DIR:bridge,DO_NOT_TRACK:"1"}});
let diagnostics = "";
child.stderr.on("data", bytes => { diagnostics = (diagnostics + bytes).slice(-5000); });
const write = obj => child.stdin.write(JSON.stringify(obj) + "\n");
const timeout = setTimeout(() => child.kill(), 90000);
const deviceRequests = new Set();
const localPrompt = "Test the device bridge. " + "Input ".repeat(410) + "Keep this final instruction.";
const fakeDevice = setInterval(async () => {
  const request = (await readdir(bridge)).find(file => file.endsWith(".request") && !deviceRequests.has(file));
  if (!request || deviceRequests.has(request)) return;
  deviceRequests.add(request);
  const input = JSON.parse(await readFile(path.join(bridge,request),"utf8"));
  assert(input.tools.some(t => t.name === "read"));
  assert(input.rows.some(row => row.body === localPrompt));
  const answer = deviceRequests.size === 1
    ? {text:"",tool:"write",arguments:JSON.stringify({path:"local.txt",content:"On-device tool result."})}
    : {text:"Device bridge checked.",tool:""};
  if (deviceRequests.size > 1) assert(input.rows.some(row => row.role === "tool write"));
  const response = path.join(bridge,request.replace(".request",".reply"));
  await writeFile(response + ".partial",JSON.stringify(answer));
  await rename(response + ".partial",response);
},50);
try {
  write({type:"prompt",message:localPrompt});
  let finished = false;
  let localSettled = false;
  for await (const line of createInterface({input:child.stdout})) {
    const event = JSON.parse(line);
    assert.notEqual(event.success,false,event.error);
    if (event.command === "get_available_models") {
      assert(event.data.models.some(m => m.provider === "apple" && m.id === "system"),"Missing Apple provider. " + diagnostics);
      if (event.id === "reloaded") {
        assert(event.data.models.some(m => m.provider === "fixture"));
        write({type:"set_model",provider:"fixture",modelId:"offline-test"});
      } else {
        await writeFile(path.join(state,"models.json"),customModels);
        await writeFile(path.join(state,"auth.json"),JSON.stringify({fixture:{type:"api_key",key:"test-only"}}));
        write({type:"prompt",id:"reload",message:"/pocketpi-refresh"});
      }
    } else if (event.id === "reload") {
      write({type:"get_available_models",id:"reloaded"});
    } else if (event.command === "set_model") {
      write({type:"prompt",message:"Write result.txt."});
    } else if (event.type === "agent_settled") {
      if (!localSettled) {
        assert.equal(deviceRequests.size, 2, "Pi did not complete the local tool turn");
        assert.equal(await readFile(path.join(run,"local.txt"),"utf8"),"On-device tool result.");
        localSettled = true;
        write({type:"get_available_models"});
        continue;
      }
      assert.equal(requests,2);
      assert.equal(await readFile(path.join(run,"result.txt"),"utf8"),"Pi wrote this.");
      finished = true;
      break;
    }
  }
  assert(finished,"Pi exited early. " + diagnostics);
  console.log("PASS: Pi registered Apple, selected a compatible API model, wrote a file, and settled.");
} finally { clearInterval(fakeDevice); clearTimeout(timeout); child.kill(); endpoint.close(); }
