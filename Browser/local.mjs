// Pi owns sessions, tool validation, permissions and the agent loop. Only inference crosses
// into Swift. No API listener, credentials, network transport or cloud fallback.
import {readFileSync} from "node:fs";
import {readFile,writeFile,rename,unlink} from "node:fs/promises";
import {join} from "node:path";
import {randomUUID} from "node:crypto";
import {setTimeout as wait} from "node:timers/promises";

export function registerLocal(pi,state) {
  const dir = process.env.POCKETPI_BROWSER_DIR || join(state,"browser-ipc");
  let catalog;
  try { catalog = JSON.parse(readFileSync(join(dir,"local.json"),"utf8")); } catch { return; }
  if (!Array.isArray(catalog) || !catalog.length) return;
  const entries = new Map(catalog.filter(m => m && typeof m.name === "string" && /^[a-zA-Z0-9_.-]{1,128}$/.test(m.id)).map(m => [m.id,m]));
  if (!entries.size) return;
  return import("@earendil-works/pi-ai").then(sdk => {
    pi.registerProvider("pocketpi-mlx",{
      api:"pocketpi-mlx",baseUrl:"local://mlx",apiKey:"on-device",
      models:[...entries.values()].map(({id,name}) => ({
        id,name,input:["text"],reasoning:false,contextWindow:24576,maxTokens:2048,
        cost:{input:0,output:0,cacheRead:0,cacheWrite:0}
      })),
      streamSimple(model,context,options = {}) {
        const stream = sdk.createAssistantMessageEventStream();
        infer(sdk,dir,entries.get(model.id),model,context,options,stream);
        return stream;
      }
    });
  });
}

function payload(sdk,entry,ctx,options) {
  const {messages} = sdk.collapseSystemMessages(ctx);
  let system = sdk.getCurrentSystemPrompt(messages) || "";
  const tools = entry.tools ? sdk.getCurrentTools(messages).map(t => ({
    type:"function",function:{name:t.name,description:t.description,parameters:t.parameters}
  })) : [];
  if (!tools.length) system += "\nThis turn is text only. Do not claim to run commands or edit files.";
  const chat = [];
  // Gemma templates start with a user turn. Keep all policy and project instructions.
  const mergeSystem = entry.mergeSystem === true;
  if (system && !mergeSystem) chat.push({role:"system",content:system});
  let prefix = mergeSystem && system ? system + "\n\n" : "";
  for (const m of messages) {
    if (m.role === "system") continue;
    const parts = typeof m.content === "string" ? [{type:"text",text:m.content}] : m.content || [];
    const text = parts.map(p => p.type === "text" ? p.text : p.type === "image" ? "[Image unavailable to this text model]" : "").join("");
    if (m.role === "assistant") {
      const calls = parts.filter(p => p.type === "toolCall").map(p => ({
        type:"function",function:{name:p.name,arguments:p.arguments}
      }));
      if (tools.length && calls.length) chat.push({role:"assistant",content:text,tool_calls:calls});
      else if (text || calls.length) chat.push({role:"assistant",content:text || JSON.stringify(calls)});
    } else if (m.role === "toolResult" && tools.length) {
      chat.push({role:"tool",name:m.toolName,content:text});
    } else {
      const content = prefix + (m.role === "toolResult" ? "Tool result from " + m.toolName + "\n" : "") + text;
      prefix = "";
      if (chat.at(-1)?.role === "user") chat.at(-1).content += "\n\n" + content;
      else chat.push({role:"user",content});
    }
  }
  return {messages:chat,tools,maxTokens:Math.max(1,Math.min(2048,options.maxTokens ?? 2048))};
}

async function infer(sdk,dir,entry,model,context,options,stream) {
  const base = join(dir,randomUUID());
  const deadline = Date.now() + 600000;
  const {signal} = options;
  const usage = {input:0,output:0,cacheRead:0,cacheWrite:0,totalTokens:0,
    cost:{input:0,output:0,cacheRead:0,cacheWrite:0,total:0}};
  const out = {role:"assistant",api:model.api,provider:model.provider,model:model.id,
    timestamp:Date.now(),content:[],usage,stopReason:"pending"};
  const emit = event => stream.push({...event,partial:out});
  const closeText = () => {
    const block = out.content[0];
    if (block?.type === "text" && !closed) {
      closed = true;
      emit({type:"text_end",contentIndex:0,content:block.text});
    }
  };
  let closed = false;
  try {
    signal?.throwIfAborted();
    if (!entry) throw Error("The selected model is no longer installed.");
    const epoch = (await readFile(join(dir,"epoch"),"utf8")).trim();
    const original = payload(sdk,entry,context,options);
    const args = await options.onPayload?.(original,model) ?? original;
    const request = JSON.stringify({epoch,deadline,tool:"local_inference",args:{...args,id:model.id}});
    if (Buffer.byteLength(request)>1048576) throw Error("context_length_exceeded: Shorten the conversation or compact it.");
    await writeFile(base+".tmp",request,{mode:0o600});
    signal?.throwIfAborted();
    await rename(base+".tmp",base+".inference");
    await options.onResponse?.({status:200,headers:{}},model);
    emit({type:"start"});
    let text = "";
    for (;;) {
      signal?.throwIfAborted();
      if (Date.now() >= deadline) throw Error("On-device generation timed out. Try a smaller model.");
      let update;
      try { update = JSON.parse(await readFile(base+".reply","utf8")); }
      catch(e) {
        if (e.code !== "ENOENT") throw e;
        try { update = JSON.parse(await readFile(base+".partial","utf8")); }
        catch(e) { if (e.code !== "ENOENT") throw e; }
      }
      if (update?.error) throw Error(update.error);
      if (update && (update.done || update.text !== text)) {
        await options.onProviderStreamEvent?.(update,model);
        if (typeof update.text !== "string" || !update.text.startsWith(text)) throw Error("Invalid local generation stream.");
        const delta = update.text.slice(text.length);
        if (delta) {
          if (!text) {
            out.content.push({type:"text",text:""});
            emit({type:"text_start",contentIndex:0});
          }
          text = out.content[0].text = update.text;
          emit({type:"text_delta",contentIndex:0,delta});
        }
        if (update.done) {
          closeText();
          for (const call of update.calls || []) {
            const fn = call.function;
            if (!entry.tools || !original.tools.some(t=>t.function.name===fn?.name) ||
                !fn.arguments || typeof fn.arguments !== "object" || Array.isArray(fn.arguments)) {
              throw Error("Invalid tool request from the local model.");
            }
            const contentIndex = out.content.length;
            const toolCall = {type:"toolCall",id:"mlx_"+randomUUID(),name:fn.name,arguments:{}};
            out.content.push(toolCall);
            emit({type:"toolcall_start",contentIndex});
            toolCall.arguments = fn.arguments;
            emit({type:"toolcall_delta",contentIndex,delta:JSON.stringify(fn.arguments)});
            emit({type:"toolcall_end",contentIndex,toolCall});
          }
          if (!out.content.length) throw Error("The local model returned no output. Try another model.");
          usage.input = update.input;
          usage.output = update.output;
          usage.totalTokens = usage.input + usage.output;
          out.stopReason = update.calls?.length ? "toolUse" : update.length ? "length" : "stop";
          stream.push({type:"done",reason:out.stopReason,message:out});
          break;
        }
      }
      await wait(80,undefined,{signal});
    }
  } catch(e) {
    closeText();
    out.stopReason = signal?.aborted ? "aborted" : "error";
    out.errorMessage = signal?.aborted ? "Cancelled" : (e.message || String(e));
    stream.push({type:"error",reason:out.stopReason,error:out});
  } finally {
    stream.end();
    await unlink(base+".inference").catch(()=>{});
    await Promise.allSettled([".tmp",".reply",".partial"].map(ext => unlink(base+ext)));
  }
}
