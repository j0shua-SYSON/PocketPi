import { randomUUID } from "node:crypto";
import { join } from "node:path";
import { readFile, writeFile, rename, unlink } from "node:fs/promises";
import { setTimeout as delay } from "node:timers/promises";
import { createAssistantMessageEventStream, getCurrentSystemPrompt, getCurrentTools } from "@earendil-works/pi-ai";

const cost = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 };
function streamLocal(model, context, options) {
  const stream = createAssistantMessageEventStream();
  const message = { role: "assistant", api: model.api, model: model.id, provider: model.provider,
    content: [], usage: {...cost, totalTokens: 0, cost}, timestamp: Date.now(), stopReason: "pending" };
  (async () => {
    const base = join(process.env.POCKETPI_BRIDGE_DIR ?? "/bridge", randomUUID());
    try {
      const tools = getCurrentTools(context.messages) ?? [];
      const rows = context.messages.filter(m => m.role !== "system").map(m => ({
        role: m.role === "toolResult" ? "tool " + m.toolName : m.role,
        body: typeof m.content === "string" ? m.content : m.content.map(block => {
          if (block.type === "text") return block.text;
          if (block.type === "toolCall") return JSON.stringify({tool:block.name, arguments:block.arguments});
          if (block.type === "image") return "[Image attachment]";
          return "";
        }).filter(Boolean).join("\n")
      }));
      const payload = {instructions: getCurrentSystemPrompt(context.messages), tools, rows};
      await writeFile(base + ".tmp", JSON.stringify(payload));
      await rename(base + ".tmp", base + ".request");
      const deadline = Date.now() + 180000;
      let reply;
      while (!reply) {
        if (options?.signal?.aborted) throw Error("Stopped");
        if (Date.now() > deadline) throw Error("The on-device model timed out.");
        try { reply = JSON.parse(await readFile(base + ".reply", "utf8")); }
        catch (e) { if (e.code !== "ENOENT") throw e; await delay(100, undefined, {signal: options?.signal}); }
      }
      if (reply.error) throw Error(reply.error);
      stream.push({type:"start", partial:message});
      if (reply.tool) {
        if (!tools.some(t => t.name === reply.tool)) throw Error("Unknown tool: " + reply.tool);
        const call = {type:"toolCall",id:randomUUID(),name:reply.tool,arguments:JSON.parse(reply.arguments)};
        message.content.push(call);
        stream.push({type:"toolcall_start",contentIndex:0,partial:message});
        stream.push({type:"toolcall_end",contentIndex:0,toolCall:call,partial:message});
        message.stopReason = "toolUse";
      } else {
        message.content.push({type:"text",text:reply.text});
        stream.push({type:"text_start",contentIndex:0,partial:message});
        stream.push({type:"text_delta",contentIndex:0,delta:reply.text,partial:message});
        stream.push({type:"text_end",contentIndex:0,content:reply.text,partial:message});
        message.stopReason = "stop";
      }
      stream.push({type:"done",reason:message.stopReason,message});
    } catch (e) {
      message.stopReason = options?.signal?.aborted ? "aborted" : "error";
      message.errorMessage = e.message;
      stream.push({type:"error",reason:message.stopReason,error:message});
    } finally {
      stream.end();
      await Promise.allSettled([".request",".reply",".tmp"].map(ext => unlink(base + ext)));
    }
  })();
  return stream;
}
export default function(pi) {
  pi.registerCommand("pocketpi-refresh", {
    description: "Reload Pi providers after editing credentials in PocketPi",
    handler: async (_args, ctx) => { await ctx.modelRegistry.refresh({allowNetwork:false}); }
  });
  pi.registerProvider("apple", {baseUrl:"local://device", apiKey:"on-device", api:"apple-foundation",
    models:[{id:"system",name:"Apple Foundation Models",reasoning:false,input:["text"],cost,
      contextWindow:4096,maxTokens:1024}], streamSimple:streamLocal});
}
