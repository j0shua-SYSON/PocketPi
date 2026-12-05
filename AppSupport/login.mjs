// This process handles only sign-in. Its stdout never carries a Pi credential.
import { createInterface } from "node:readline";
import { randomUUID } from "node:crypto";
import { ModelRuntime, SettingsManager } from "../node_modules/@earendil-works/pi-coding-agent/dist/bundle/index.js";

const input = createInterface({input:process.stdin});
const controller = new AbortController();
let attempt, reply;
const emit = event => process.stdout.write(JSON.stringify({type:"pocketpi_login",attempt,...event})+"\n");

async function login(provider) {
  const signal = controller.signal;
  try {
    const runtime = await ModelRuntime.create({allowModelNetwork:false,signal});
    const choice = runtime.getProviders().find(p=>p.id===provider);
    if (!choice?.auth.oauth || provider==="anthropic") throw Error("Unsupported sign-in");
    const settings = SettingsManager.create(process.cwd(),process.env.PI_CODING_AGENT_DIR,{projectTrusted:false});
    await runtime.login(provider,"oauth",{
      signal,
      notify(event) { emit({event}); },
      prompt({signal:cancelled,...prompt}) {
        const id = randomUUID();
        const stop = cancelled ? AbortSignal.any([signal,cancelled]) : signal;
        return new Promise((resolve,reject) => {
          stop.throwIfAborted();
          const finish = value => {
            stop.removeEventListener("abort",abort);
            if (reply?.id === id) reply = undefined;
            if (value === undefined) { emit({dismissPrompt:id}); reject(Error("Prompt ended")); }
            else resolve(value);
          };
          const abort = () => finish(undefined);
          reply = {id,finish};
          stop.addEventListener("abort",abort,{once:true});
          emit({prompt:{...prompt,id}});
        });
      }
    },{agentName:"PocketPi",getDeviceId:()=>settings.getOrCreateDeviceId()});
    try {
      await runtime.refresh({providers:[provider],allowNetwork:true,signal:AbortSignal.any([signal,AbortSignal.timeout(12000)])});
    } catch { /* The credential is already committed by Pi. */ }
    emit({outcome:"connected"});
  } catch {
    emit({outcome:signal.aborted ? "cancelled" : "failed"});
  } finally { input.close(); process.stdin.pause(); }
}
input.on("line",line=>{
  let msg; try { msg=JSON.parse(line); } catch { return; }
  if (!attempt && msg.type==="begin" && typeof msg.attempt==="string") {
    attempt=msg.attempt;
    void login(msg.provider);
  } else if (msg.attempt===attempt && msg.type==="answer" && reply && msg.id===reply.id && typeof msg.value==="string") {
    reply.finish(msg.value);
  } else if (msg.attempt===attempt && msg.type==="cancel") { controller.abort(); }
});
input.on("close",()=>controller.abort());
