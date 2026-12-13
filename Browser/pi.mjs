import {readFileSync} from "node:fs";
import {browserCommand,description,schema,searchCommand,searchDescription,searchSchema,deviceCommand,deviceDescription,deviceSchema,canvasCommand,canvasDescription,canvasSchema,phoneCommand,phoneDescription,phoneSchema} from "./commands.mjs";
import {registerLocal} from "./local.mjs";
import {checkpoints} from "./checkpoints.mjs";
export default function(pi) {
  const state = process.env.PI_CODING_AGENT_DIR || "/state";
  const changes = checkpoints(state);
  pi.on("before_agent_start",event=>({systemPrompt:event.systemPrompt+
    "\n\n## PocketPi Live Canvas\nFor an interactive or visual result such as a chart, form, dashboard or diagram, create .pocketpi/canvas/index.html in the active workspace using your normal file tools. Use relative CSS, JS and data files in that directory. Edits reload the native Canvas tab and keep the user's scroll position. Bundle assets locally: the canvas has no external network access, but these libraries are built in: <script src=\"/_pocketpi/chart.js\"></script> (Chart.js 4) and <script src=\"/_pocketpi/marked.js\"></script> (marked). Match the app's look with the CSS variables --pocketpi-accent, --pocketpi-background, --pocketpi-secondary-background, --pocketpi-text, --pocketpi-secondary-text, --pocketpi-separator, --pocketpi-fill, --pocketpi-font and --pocketpi-mono (they switch with light and dark mode; color-scheme is already light dark), and font: -apple-system-body to follow the user's text size."+
    "\nPage APIs on window.pocketpi: state.get(key, fallback) / state.set(key, value) / state.keys() / state.clear() keep JSON across reloads and launches; read(path) returns a Promise for a UTF-8 file relative to the working folder, and onChange(path => ...) fires when a file you read changes, so dashboards can update without rewriting the page; haptic(style) with light, medium, heavy, success, warning, error or selection. After a user gesture: emit(name, JSONData) or prompt(text) offer a visible follow-up in this chat (event names are 1 to 64 letters, digits, dots, dashes or underscores; emit throws an Error for any other name), and copy(text) copies to the clipboard."+
    "\nAfter creating or changing the canvas, call the canvas tool to see the rendered page with its console output and errors, fix any problems, then tell the user the canvas is ready."+
"\n\n## PocketPi Local Servers\nServers you start in the shell (for example npm run dev or python3 -m http.server) listen on this device itself. Start long-running servers in the background (for example with nohup … &) so the shell returns, then open http://127.0.0.1:PORT with the browser tool to check them. PocketPi shows running servers to the user, who can open them in the Browser tab."+
"\n\n## PocketPi Project Setup\nThe workstation is Alpine Linux; install system packages with apk add --no-cache. When a project needs packages or tools installed (apk, pip, npm and so on), also add those commands to .pocketpi/setup.sh in the project, so the user can repeat the setup from Folders after a restore or on another device. Keep the script idempotent and start it with set -e."}));
  pi.on("agent_start",() => { changes.begin(); checkedSites.clear(); });
  pi.on("agent_end",async (_event,ctx) => {
    try { await changes.finish(ctx); } catch { ctx.ui.notify("Couldn’t finish recording this task’s file changes.","warning"); }
  });
  // "Always Allow" remembers a command's program (and subcommand, such as "npm test"). Commands that chain or
  // redirect with shell syntax always ask, so a remembered prefix can't smuggle in another program.
  const shellSyntax = /[;&|`$<>(){}\n\\]/;
  const neverRemembered = new Set(["rm","sudo","su","doas","dd","mkfs","sh","bash","ash","zsh","eval","exec","xargs","env","find","nohup","chmod","chown","mv","kill","pkill","killall"]);
  function rememberable(command) {
    const text = String(command ?? "").trim();
    if (!text || shellSyntax.test(text)) return "";
    const words = text.split(/\s+/);
    if (neverRemembered.has(words[0])) return "";
    return words.length > 1 && /^[a-z][a-z0-9:_.-]*$/i.test(words[1]) ? words[0]+" "+words[1] : words[0];
  }
  function alwaysAllowed(command,list) {
    const text = String(command ?? "").trim();
    if (!Array.isArray(list) || !text || shellSyntax.test(text)) return false;
    return list.some(prefix => typeof prefix === "string" && prefix !== "" && (text === prefix || text.startsWith(prefix+" ")));
  }
  function editList(input) {
    let edits = input?.edits;
    if (typeof edits === "string") { try { edits = JSON.parse(edits); } catch { edits = []; } }
    if (edits && !Array.isArray(edits)) edits = [edits];
    if (!edits && typeof input?.oldText === "string") edits = [{oldText:input.oldText,newText:input.newText}];
    return (edits ?? []).slice(0,20).map(edit => ({old:String(edit?.oldText ?? "").slice(0,20000),new:String(edit?.newText ?? "").slice(0,20000)}));
  }
  // What the approval card in PocketPi shows: the command, or the file with what would change.
  function approval(kind,target,extra = {}) { return "pocketpi.approval.v2\n"+JSON.stringify({kind,target:String(target ?? ""),...extra}); }
  function preferences() {
    const denied = {commands:"deny",fileChanges:"deny",browserChanges:"deny",phone:"deny"};
    try {
        const opts = JSON.parse(readFileSync(state+"/pocketpi-controls.json","utf8"));
        if (!opts || typeof opts !== "object" || Array.isArray(opts) || ![1,2].includes(opts.version ?? 1)) return denied;
        if (opts.webSearch !== undefined && typeof opts.webSearch !== "boolean") return denied;
        if (opts.browserSites !== undefined && (!opts.browserSites || typeof opts.browserSites !== "object" || Array.isArray(opts.browserSites))) return denied;
        const policies = [opts.commands,opts.fileChanges,opts.browserChanges,opts.phone,...Object.values(opts.browserSites ?? {})];
        if (policies.some(p => p !== undefined && !["ask","deny","allow"].includes(p))) return denied;
        if (opts.allowedCommands !== undefined && (!Array.isArray(opts.allowedCommands) || opts.allowedCommands.some(v => typeof v !== "string"))) return denied;
        return opts;
    } catch (error) { return error.code === "ENOENT" ? {} : denied; }
}
// ios_device saves into PocketPi's own files or a connected folder, which Pi sees at /workspace and /mnt/<folder id>.
  // Returns that path, or "" for a folder ID PocketPi wouldn't recognize (the app refuses those itself).
  function devicePath(input) {
    const root = String(input?.root ?? "workspace"), path = String(input?.path ?? "");
    const base = root === "workspace" ? "/workspace" : /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(root) ? "/mnt/"+root.toLowerCase() : "";
    return base && path ? base+"/"+path : "";
  }
  // A site the way PocketPi's browser names it in Settings: scheme://host, plus the port if the address has one.
  function siteOf(address) {
    try {
      const url = new URL(address);
      return url.protocol.slice(0,-1)+"://"+url.hostname.replace(/^\[(.*)\]$/,"$1").toLowerCase()+(url.port ? ":"+url.port : "");
    } catch { return ""; }
  }
  // Browser snapshots say which site each document is on and name its controls, so a click or fill on that
  // document can be checked against the site's own setting and shown to the person before it runs.
  const webPages = new Map();
  const checkedSites = new Map();
  function rememberPage(content) {
    for (const part of Array.isArray(content) ? content : []) {
      let page;
      try { page = part?.type === "text" ? JSON.parse(part.text) : undefined; } catch { continue; }
      if (typeof page?.document !== "string" || typeof page?.url !== "string" || !siteOf(page.url)) continue;
      const refs = new Map();
      for (const line of String(page.content ?? "").split("\n")) {
        const match = /^\s*(?:-\s*)?(.*\S)\s*\[ref=@?(\d+)\]\s*$/.exec(line);
        // A page can put "[ref=…]" in a control's name; a ref named twice is shown by number only.
        if (match) refs.set(match[2],refs.has(match[2]) ? "" : match[1].slice(0,200));
      }
      webPages.delete(page.document);
      webPages.set(page.document,{site:siteOf(page.url),refs});
      while (webPages.size > 8) webPages.delete(webPages.keys().next().value);
    }
  }
  // Clicks and form input follow the site's own setting from the browser's page menu, or else the browser
  // setting in Permissions. Never Allow in Permissions wins over every site.
  async function browserGate(event,ctx,options) {
    const action = event.input?.action;
    if (action !== "click" && action !== "fill") return;
    const global = options.browserChanges ?? "allow";
    if (global === "deny") return {block:true,reason:"Browser clicks and form input are set to Never Allow in PocketPi’s Permissions settings."};
    const page = webPages.get(String(event.input?.document ?? ""));
    const own = page ? options.browserSites?.[page.site] : undefined;
    const policy = ["allow","ask","deny"].includes(own) ? own : global;
    if (page && policy === "deny") return {block:true,reason:"Pi’s access to "+page.site+" is set to Never Allow in the browser’s page menu."};
    if (policy !== "allow") {
      if (!page) return {block:true,reason:"Take a snapshot of the page first, so PocketPi can show which site this is before asking."};
      if (!ctx.hasUI) return {block:true,reason:"This action requires your permission in PocketPi."};
      const ref = String(event.input?.ref ?? "").trim().replace(/^(?:ref=)?@?/,"");
      const named = page.refs.get(ref);
      const element = named ? named+" (@"+ref+")" : "@"+ref;
      const text = String(event.input?.text ?? "").slice(0,2000);
      const step = action === "fill" ? "Type “"+text+"” into "+element : "Click "+element;
      const title = action === "fill" ? "Type on a website?" : "Click on a website?";
      const card = approval("browser",page.site+"\n"+step,{site:page.site,action,element,text});
      if (!(await ctx.ui.confirm(title,card))) return {block:true,reason:"You declined this action."};
    }
    // The app checks the page is still on this site before acting.
    if (page) checkedSites.set(event.toolCallId,page.site);
  }
  pi.on("tool_call",async (event,ctx) => {
    const options = preferences();
    if (event.toolName === "web_search" && !options.webSearch) {
      return {block:true,reason:"Web search is off in PocketPi settings."};
    }
    if (event.toolName === "phone") {
      // Calendar, reminders, contacts, photos, location, notifications and Shortcuts: one setting in PocketPi.
      const access = options.phone ?? "allow";
      if (access === "deny" || (access !== "allow" && !ctx.hasUI)) return {block:true,reason:"Phone access is off in PocketPi settings."};
      const detail = [event.input?.action,event.input?.title ?? event.input?.name ?? event.input?.query].filter(Boolean).join(": ");
      if (access !== "allow" && !(await ctx.ui.confirm("Use your phone?",approval("phone",detail)))) return {block:true,reason:"You declined this action."};
      return;
    }
    if (event.toolName === "browser") return browserGate(event,ctx,options);
    // ios_device "write" creates or replaces a file in PocketPi or a connected folder: a file change like write.
    const device = event.toolName === "ios_device" && event.input?.action === "write";
    const writing = device || ["bash","write","edit"].includes(event.toolName);
    if (!writing) return;
    // Commands and file changes are set separately in PocketPi; anything unset means full access.
    const policy = (event.toolName === "bash" ? options.commands ?? options.fileChanges : options.fileChanges) ?? "allow";

    if (policy === "deny" || (policy !== "allow" && !ctx.hasUI)) return {block:true,reason:"This action requires your permission in PocketPi."};
    const target = device ? devicePath(event.input) : event.input.path || event.input.command || "";
    if (device && !target) return {block:true,reason:"Give a file path, and a folder ID from the roots action (or workspace)."};
    const name = event.toolName === "bash" ? "Run a command" : "Change a file";
    const remembered = event.toolName === "bash" && alwaysAllowed(event.input.command,options.allowedCommands);
    const content = device ? event.input.text : event.input.content;
    const detail = event.toolName === "bash" ? approval("command",target,{remember:rememberable(event.input.command)})
      : event.toolName === "edit" ? approval("edit",target,{edits:editList(event.input)})
      : approval("write",target,{content:String(content ?? "").slice(0,40000)});
    const allowed = policy === "allow" || (policy === "ask" && remembered) || await ctx.ui.confirm(name+"?",detail);
    if (!allowed) return {block:true,reason:"You declined this action."};
    // Checkpoints cover the working folder, so a device write is recorded when it lands there.
    const recorded = device ? {toolName:"write",input:{path:target}} : event;
    try { await changes.before(recorded,ctx); }
    catch { return {block:true,reason:"The workspace checkpoint couldn’t be saved. Check storage and folder access before trying again."}; }
  });
  pi.registerTool({name:"browser",label:"Browser",description,parameters:schema,
    async execute(id,args,signal) {
      // Only the permission gate above names the checked site; a site in the arguments is never passed on.
      const {site:_given,...request} = args ?? {};
      const site = checkedSites.get(id);
      checkedSites.delete(id);
      const content = await browserCommand(site ? {...request,site} : request,signal);
      if (args.action === "snapshot") rememberPage(content);
      return {content,details:{action:args.action}};
    }
  });
  pi.registerTool({name:"canvas",label:"Canvas",description:canvasDescription,parameters:canvasSchema,
    async execute(_id,args,signal) { return {content:await canvasCommand(args,signal),details:{width:args?.width ?? 390,appearance:args?.appearance ?? "light"}}; }
  });
  pi.registerTool({name:"phone",label:"iPhone",description:phoneDescription,parameters:phoneSchema,
    async execute(_id,args,signal) { return {content:await phoneCommand(args,signal),details:{action:args.action}}; }
  });
  pi.registerTool({name:"ios_device",label:"iOS device",description:deviceDescription,parameters:deviceSchema,
    async execute(_id,args,signal) { return {content:await deviceCommand(args,signal),details:{action:args.action}}; }
  });
  // Always registered, so turning search on in Settings works in chats that started while it was off;
  // the permission gate above blocks it while it's off.
  pi.registerTool({name:"web_search",label:"Web search",description:searchDescription,parameters:searchSchema,
    async execute(_id,args,signal) { return {content:await searchCommand(args,signal),details:{query:args.query}}; }
  });
  return registerLocal(pi,state);
}
