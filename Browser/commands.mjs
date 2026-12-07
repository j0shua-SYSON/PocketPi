import {randomUUID} from "node:crypto";
import {join} from "node:path";
import {readFile,writeFile,rename,unlink} from "node:fs/promises";
import {setTimeout as delay} from "node:timers/promises";

export const description = "Operate the shared PocketPi WebKit tab. Open an HTTP(S) URL, take a snapshot with element refs, click or fill a ref from that document, go back or forward, or take a screenshot.";
export const schema = {type:"object", properties:{
  action:{type:"string",enum:["open","snapshot","click","fill","back","forward","screenshot"]},
  url:{type:"string",description:"HTTP or HTTPS address for open"},
  document:{type:"string",description:"Document ID from the latest snapshot for click and fill"},
  ref:{type:"string",description:"Element ref from the snapshot, such as @4"},
  text:{type:"string",description:"Value for fill"}
},required:["action"],additionalProperties:false};

export async function browserCommand(args,signal) {
  if (!schema.properties.action.enum.includes(args.action)) throw Error("Unknown browser action");
  return nativeCommand("browser",args,signal);
}

export const searchDescription = "Search the web through the configured PocketPi search service without opening a browser tab. Returns titles, URLs and snippets.";
export const searchSchema = {type:"object",properties:{
  query:{type:"string",minLength:1,maxLength:600,description:"Web search query"},
  count:{type:"integer",minimum:1,maximum:10,description:"Maximum results (default 5)"}
},required:["query"],additionalProperties:false};
export function searchCommand(args,signal) {
  if (typeof args.query !== "string" || !args.query.trim() || args.query.length > 600) throw Error("Search requires a query of 1–600 characters.");
  return nativeCommand("web_search",args,signal);
}

async function nativeCommand(tool,args,signal,timeout=35000) {
  const dir = process.env.POCKETPI_BROWSER_DIR || "/state/browser-ipc";
  const epoch = (await readFile(join(dir,"epoch"),"utf8")).trim();
  const base = join(dir,randomUUID());
  const deadline = Date.now()+timeout;
  try {
    await writeFile(base+".tmp",JSON.stringify({epoch,deadline,tool,args}),{mode:0o600});
    await rename(base+".tmp",base+".request");
    let interval = 12;
    while (Date.now()<deadline) {
      signal?.throwIfAborted();
      try {
        const r = JSON.parse(await readFile(base+".reply","utf8"));
        if (r.error) throw Error(r.error);
        const content = [];
        if (r.image) content.push({type:"image",mimeType:"image/jpeg",data:r.image});
        for (const image of Array.isArray(r.images) ? r.images : []) content.push({type:"image",mimeType:"image/jpeg",data:image});
        if (r.result !== undefined || (!r.image && !r.images)) content.push({type:"text",text:JSON.stringify(r.result)});
        return content;
      } catch(e) { if(e.code!=="ENOENT") throw e; }
      await delay(interval,undefined,{signal});
      interval = Math.min(240,interval*2);
    }
    throw Error(tool + " did not respond before the request expired.");
  } finally {
    await unlink(base+".request").catch(()=>{});
    await Promise.allSettled([".tmp",".reply"].map(s=>unlink(base+s)));
  }
}

export const canvasDescription = "Look at the PocketPi Live Canvas (.pocketpi/canvas/index.html in the working folder) the way the user sees it. Returns a screenshot plus the page title, visible text, console messages and JavaScript errors. Use it after creating or changing the canvas to check that it renders and works, and fix any problems before telling the user it is ready.";
export const canvasSchema = {type:"object",properties:{
  width:{type:"integer",minimum:320,maximum:1280,description:"Viewport width in points (default 390, a phone; 820 is a tablet)"},
  appearance:{type:"string",enum:["light","dark"],description:"Color scheme to render (default light)"}
},additionalProperties:false};
export function canvasCommand(args,signal) {
  const options = args && typeof args === "object" ? args : {};
  if (options.appearance !== undefined && !canvasSchema.properties.appearance.enum.includes(options.appearance)) throw Error("Appearance must be light or dark");
  return nativeCommand("canvas",options,signal);
}

export const deviceDescription = "Inspect the iOS device and work with text files in PocketPi or an authorized Files folder. List roots to get folder IDs. Update a file with the sha256 from read. Omit sha256 only when creating a new file.";
export const deviceSchema = {type:"object",properties:{
  action:{type:"string",enum:["info","roots","list","read","write"]},
  root:{type:"string"},path:{type:"string",description:"Relative file or directory path"},
  text:{type:"string",maxLength:65536},sha256:{type:"string",pattern:"^[0-9a-f]{64}$"},
  after:{type:"string",description:"Cursor from a directory listing"}
},required:["action"],additionalProperties:false};
export function deviceCommand(args,signal) {
  if(!deviceSchema.properties.action.enum.includes(args.action)) throw Error("Unknown iOS device action");
  return nativeCommand("ios_device",args,signal);
}

export const phoneDescription = "Use the person's iPhone data and apps, with their permission: read and add calendar events; read, add and complete reminders; look up contacts; look at recent photos (returned as images); get the current location; schedule a notification; and run one of their Shortcuts with text input (returns its text output). Dates are ISO 8601. iOS asks the person for access the first time each kind of data is used; if access is refused, say so and continue without it.";
export const phoneSchema = {type:"object",properties:{
  action:{type:"string",enum:["calendar_events","calendar_create","reminders","reminder_create","reminder_complete","contacts","photos","location","notify","shortcut"]},
  from:{type:"string",description:"ISO 8601 start (calendar_events, photos); defaults to now (calendar) or no limit (photos)"},
  days:{type:"integer",minimum:1,maximum:62,description:"How many days from `from` to list (calendar_events, default 7)"},
  title:{type:"string",maxLength:500},
  start:{type:"string",description:"ISO 8601 event start (calendar_create)"},
  end:{type:"string",description:"ISO 8601 event end (calendar_create; default one hour after start)"},
  allDay:{type:"boolean"},
  due:{type:"string",description:"ISO 8601 due date (reminder_create)"},
  notes:{type:"string",maxLength:4000},
  location:{type:"string",maxLength:500,description:"Event location (calendar_create)"},
  list:{type:"string",description:"Reminder list name (reminders, reminder_create)"},
  id:{type:"string",description:"Reminder id (reminder_complete)"},
  query:{type:"string",maxLength:200,description:"Name to search for (contacts)"},
  count:{type:"integer",minimum:1,maximum:6,description:"How many recent photos (photos, default 3)"},
  body:{type:"string",maxLength:1000,description:"Notification text (notify)"},
  at:{type:"string",description:"Future ISO 8601 time to notify (notify); give this or seconds"},
  seconds:{type:"integer",minimum:1,maximum:2592000,description:"Notify after this many seconds (notify)"},
  name:{type:"string",maxLength:200,description:"Shortcut name (shortcut)"},
  input:{type:"string",maxLength:20000,description:"Text passed to the Shortcut (shortcut)"}
},required:["action"],additionalProperties:false};
export function phoneCommand(args,signal) {
  if(!phoneSchema.properties.action.enum.includes(args?.action)) throw Error("Unknown phone action");
  // Running a Shortcut switches to the Shortcuts app and back, which can take a while.
  return nativeCommand("phone",args,signal,args.action === "shortcut" ? 150000 : 60000);
}
