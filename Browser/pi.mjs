import {readFileSync} from "node:fs";
import {browserCommand,description,schema,searchCommand,searchDescription,searchSchema,deviceCommand,deviceDescription,deviceSchema} from "./commands.mjs";
import {checkpoints} from "./checkpoints.mjs";
export default function(pi) {
  const state = process.env.PI_CODING_AGENT_DIR || "/state";
  const changes = checkpoints(state);
  pi.on("before_agent_start",event=>({systemPrompt:event.systemPrompt+
    "\n\n## PocketPi Live Canvas\nFor an interactive or visual result such as a chart, form, dashboard or diagram, create .pocketpi/canvas/index.html in the active workspace using your normal file tools. Use relative CSS, JS and data files in that directory. Edits reload the native Canvas tab. Bundle assets locally. The canvas has no external network access. After a user gesture, window.pocketpi.emit(name, JSONData) or window.pocketpi.prompt(text) can offer a visible follow-up in this chat. Tell the user when the canvas is ready."}));
  pi.on("agent_start",() => changes.begin());
  pi.on("agent_end",async (_event,ctx) => {
    try { await changes.finish(ctx); } catch { ctx.ui.notify("Couldn’t finish recording this task’s file changes.","warning"); }
  });
  function preferences() {
    try { return JSON.parse(readFileSync(state+"/pocketpi-controls.json","utf8")); }
    catch { return {}; }
  }
  pi.on("tool_call",async (event,ctx) => {
    const options = preferences();
    if (event.toolName === "web_search" && !options.webSearch) {
      return {block:true,reason:"Web search is off in PocketPi settings."};
    }
    const writing = ["bash","write","edit"].includes(event.toolName);
    if (!writing) return;
    const policy = options.fileChanges;

    if (policy === "deny" || (policy !== "allow" && !ctx.hasUI)) return {block:true,reason:"This action requires your permission in PocketPi."};
    const target = event.input.path || event.input.command || "";
    const name = event.toolName === "bash" ? "Run a command" : "Change a file";
    const allowed = policy === "allow" || await ctx.ui.confirm(name+"?","pocketpi.approval.v1\n"+String(target));
    if (!allowed) return {block:true,reason:"You declined this action."};
    try { await changes.before(event,ctx); }
    catch { return {block:true,reason:"The workspace checkpoint couldn’t be saved. Check storage and folder access before trying again."}; }
  });
  pi.registerTool({name:"browser",label:"Browser",description,parameters:schema,
    async execute(_id,args,signal) { return {content:await browserCommand(args,signal),details:{action:args.action}}; }
  });
  pi.registerTool({name:"ios_device",label:"iOS device",description:deviceDescription,parameters:deviceSchema,
    async execute(_id,args,signal) { return {content:await deviceCommand(args,signal),details:{action:args.action}}; }
  });
  if (preferences().webSearch) pi.registerTool({name:"web_search",label:"Web search",description:searchDescription,parameters:searchSchema,
    async execute(_id,args,signal) { return {content:await searchCommand(args,signal),details:{query:args.query}}; }
  });
}
