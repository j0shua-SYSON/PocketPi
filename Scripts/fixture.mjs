import assert from "node:assert/strict";
import { createServer } from "node:http";
import { once } from "node:events";
import { writeFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";

export async function startFixture() {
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
  return {endpoint, customModels, requests:() => requests};
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const {customModels} = await startFixture();
  await writeFile(process.argv[2], customModels);
}
