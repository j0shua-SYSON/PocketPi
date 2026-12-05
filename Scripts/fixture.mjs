import assert from "node:assert/strict";
import { createServer } from "node:http";
import { once } from "node:events";
import { writeFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";

export async function startFixture() {
  let requests = 0;
  const endpoint = createServer((req, res) => {
    respond(req, res).catch(error => {
      console.error("Fixture rejected request:", error.message);
      if (!res.headersSent) res.writeHead(400, {"Content-Type":"application/json"});
      res.end(JSON.stringify({error:{message:error.message}}));
    });
  });
  async function respond(req, res) {
    if (req.method === "GET") {
      res.writeHead(200, {"Content-Type":"text/html;charset=utf-8"});
      res.end('<!doctype html><title>Pi browser fixture</title><h1>Workspace preview</h1><label>Project<input id="project"></label><button onclick="document.querySelector(\'output\').textContent=document.querySelector(\'input\').value">Save</button><output></output>');
      return;
    }
    let raw = "";
    for await (const bytes of req) raw += bytes;
    const body = JSON.parse(raw);
    assert.equal(req.url, "/v1/chat/completions");
    assert.equal(req.headers.authorization, "Bearer test-only");
    assert.equal(body.model, "offline-test");
    assert(body.tools.some(tool => tool.function.name === "write"));
    requests++;
    const history = body.messages;
    const browserTask = history.some(m => m.role === "user" && JSON.stringify(m.content).includes("Browse the fixture"));
    let call, answer = "Finished.";
    if (browserTask) {
      assert(body.tools.some(t => t.function.name === "browser"));
      const last = history.findLastIndex(m => m.role === "user");
      const results = history.slice(last+1).filter(m => m.role === "tool");
      const actions = ["open","snapshot","fill","click","snapshot"];
      if (results.length < actions.length) {
        const action = actions[results.length];
        const args = {action};
        if (action === "open") args.url = "http://localhost:" + endpoint.address().port + "/preview";
        if (action === "fill" || action === "click") {
          const snap = JSON.parse(results[1].content);
          const target = action === "fill" ? 'input "Project"' : 'button "Save"';
          const ref = snap.content.split("\n").find(s => s.trimStart().startsWith(target))?.match(/ref=(@\d+)/)?.[1];
          assert(ref, "Missing " + target + " in WebKit snapshot: " + snap.content);
          Object.assign(args,{document:snap.document,ref});
          if (action === "fill") args.text = "Browser proof";
        }
        call = {id:"web"+results.length,name:"browser",args};
      } else {
        assert(JSON.parse(results.at(-1).content).text.includes("Browser proof"));
        answer = "Browser verified.";
      }
    } else if (!history.some(m => m.role === "tool")) {
      call = {id:"file1",name:"write",args:{path:"result.txt",content:"Pi wrote this."}};
    } else assert(history.some(m => m.role === "tool"));
    const delta = call ? {role:"assistant",tool_calls:[{index:0,id:call.id,type:"function",
      function:{name:call.name,arguments:JSON.stringify(call.args)}}]} : {role:"assistant",content:answer};
    res.writeHead(200, {"Content-Type":"text/event-stream"});
    for (const [d, finish] of [[delta,null],[{},call ? "tool_calls" : "stop"]]) {
      res.write("data: " + JSON.stringify({id:"fixture",object:"chat.completion.chunk",model:body.model,
        choices:[{index:0,delta:d,finish_reason:finish}]}) + "\n\n");
    }
    res.end("data: [DONE]\n\n");
  }
  endpoint.listen(0, "127.0.0.1");
  await once(endpoint,"listening");
  const customModels = JSON.stringify({providers:{fixture:{
    baseUrl:"http://127.0.0.1:" + endpoint.address().port + "/v1",api:"openai-completions",authHeader:true,
    models:[{id:"offline-test",reasoning:false,input:["text"]}]}}});
  return {endpoint, customModels, requests:() => requests};
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const {customModels} = await startFixture();
  await writeFile(process.argv[2], customModels);
}
