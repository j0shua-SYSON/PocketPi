import assert from "node:assert/strict";
import {mkdtemp,readFile,readdir,writeFile,rename} from "node:fs/promises";
import path from "node:path";
import {setTimeout as delay} from "node:timers/promises";
import {Client} from "../work/browser-build/node_modules/@modelcontextprotocol/sdk/dist/esm/client/index.js";
import {StdioClientTransport} from "../work/browser-build/node_modules/@modelcontextprotocol/sdk/dist/esm/client/stdio.js";

const dir = await mkdtemp(path.resolve("work/tmp/mcp-"));
await writeFile(path.join(dir,"epoch"),"test-session");
const server = path.resolve("work/guest/opt/pi/browser/server.mjs");
const client = new Client({name:"pocketpi-ci",version:"1"});
try {
  await client.connect(new StdioClientTransport({command:process.argv[2],args:[server],
    env:{POCKETPI_BROWSER_DIR:dir,BUN_RUNTIME_TRANSPILER_CACHE_PATH:"0"},stderr:"inherit"}));
  const tools = await client.listTools();
  assert(tools.tools.some(t=>t.name==="browser" && t.inputSchema.properties.action.enum.includes("snapshot")));
  assert(tools.tools.some(t=>t.name==="web_search" && t.inputSchema.required.includes("query")));
  const call = client.callTool({name:"browser",arguments:{action:"snapshot"}});
  let name;
  for(let i=0;i<80 && !name;i++) { name=(await readdir(dir)).find(f=>f.endsWith(".request")); if(!name) await delay(50); }
  assert(name,"MCP did not dispatch the browser request");
  const request = JSON.parse(await readFile(path.join(dir,name),"utf8"));
  assert.equal(request.epoch,"test-session");
  assert.equal(request.args.action,"snapshot");
  const reply=path.join(dir,name.replace(".request",".reply"));
  await writeFile(reply+".tmp",JSON.stringify({result:{title:"WebKit fixture"}}));
  await rename(reply+".tmp",reply);
  assert.equal(JSON.parse((await call).content[0].text).title,"WebKit fixture");
  console.log("PASS: MCP initialized, listed the native browser tool and completed a tool call.");
} finally { await client.close(); }
