import {Server} from "@modelcontextprotocol/sdk/server/index.js";
import {StdioServerTransport} from "@modelcontextprotocol/sdk/server/stdio.js";
import {CallToolRequestSchema,ListToolsRequestSchema} from "@modelcontextprotocol/sdk/types.js";
import {browserCommand,description,schema} from "./commands.mjs";
const server = new Server({name:"pocketpi-browser",version:"0.1.0"},{capabilities:{tools:{}}});
server.setRequestHandler(ListToolsRequestSchema,async()=>({tools:[{name:"browser",description,inputSchema:schema}]}));
server.setRequestHandler(CallToolRequestSchema,async(request,extra)=>{
  if(request.params.name!=="browser") throw Error("Unknown tool");
  try { return {content:await browserCommand(request.params.arguments,extra.signal)}; }
  catch(error) { return {isError:true,content:[{type:"text",text:error.message}]}; }
});
await server.connect(new StdioServerTransport());
