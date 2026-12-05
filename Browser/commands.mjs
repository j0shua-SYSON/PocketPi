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
  const dir = process.env.POCKETPI_BROWSER_DIR || "/state/browser-ipc";
  const epoch = (await readFile(join(dir,"epoch"),"utf8")).trim();
  const base = join(dir,randomUUID());
  const deadline = Date.now()+35000;
  try {
    await writeFile(base+".tmp",JSON.stringify({epoch,deadline,args}),{mode:0o600});
    await rename(base+".tmp",base+".request");
    while (Date.now()<deadline) {
      signal?.throwIfAborted();
      try {
        const r = JSON.parse(await readFile(base+".reply","utf8"));
        if (r.error) throw Error(r.error);
        if (r.image) return [{type:"image",mimeType:"image/jpeg",data:r.image}];
        return [{type:"text",text:JSON.stringify(r.result)}];
      } catch(e) { if(e.code!=="ENOENT") throw e; }
      await delay(90,undefined,{signal});
    }
    throw Error("WebKit did not respond before the request expired.");
  } finally {
    await Promise.allSettled([".tmp",".request",".reply"].map(s=>unlink(base+s)));
  }
}
