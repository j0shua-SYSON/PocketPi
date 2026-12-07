import {Server} from "@modelcontextprotocol/sdk/server/index.js";
import {StdioServerTransport} from "@modelcontextprotocol/sdk/server/stdio.js";
import {CallToolRequestSchema,ListToolsRequestSchema} from "@modelcontextprotocol/sdk/types.js";
import {browserCommand,description,schema,searchCommand,searchDescription,searchSchema,deviceCommand,deviceDescription,deviceSchema} from "./commands.mjs";
const server = new Server({name:"pocketpi-browser",version:"0.1.0"},{capabilities:{tools:{}}});
server.setRequestHandler(ListToolsRequestSchema,async()=>({tools:[{name:"browser",description,inputSchema:schema},
  {name:"ios_device",description:deviceDescription,inputSchema:deviceSchema},
  {name:"web_search",description:searchDescription,inputSchema:searchSchema}]}));
server.setRequestHandler(CallToolRequestSchema,async(request,extra)=>{
  const fn = request.params.name==="browser" ? browserCommand : request.params.name==="web_search" ? searchCommand : request.params.name==="ios_device" ? deviceCommand : undefined;
  if(!fn) throw Error("Unknown tool");
  try { return {content:await fn(request.params.arguments,extra.signal)}; }
  catch(error) { return {isError:true,content:[{type:"text",text:error.message}]}; }
});
await server.connect(new StdioServerTransport());
