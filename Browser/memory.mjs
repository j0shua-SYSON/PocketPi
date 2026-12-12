import {openSync, readSync, closeSync, readFileSync} from "node:fs";
import {join} from "node:path";
import registerMemory from "./pi-memory.mjs";

export default function register(pi) {
  const state = process.env.PI_CODING_AGENT_DIR || "/state";
  function preferences() {
    const paused = {memory:false,persona:false};
    try {
      const value = JSON.parse(readFileSync(join(state,"memory-preferences.json"),"utf8"));
      return typeof value?.memory === "boolean" && typeof value?.persona === "boolean" ? value : paused;
    } catch (error) {
      return error.code === "ENOENT" ? {memory:true,persona:true} : paused;
    }
  }
  // Pi owns the extension lifecycle. Gate upstream callbacks on the current
  // device preference so switching memory off also affects the active chat.
  const gated = Object.create(pi);
  gated.on = (name,handler) => pi.on(name,(...args) => {
    if (preferences().memory !== false) return handler(...args);
  });
  registerMemory(gated);
  pi.on("before_agent_start",event => {
    if (preferences().persona === false) return;
    let fd;
    try {
      fd = openSync(join(state,"SOUL.md"),"r");
      const bytes = Buffer.alloc(16384);
      const text = bytes.subarray(0,readSync(fd,bytes)).toString("utf8").trim();
      if (text) return {systemPrompt:event.systemPrompt+"\n\n## Personal instructions\n"+text};
    } catch (err) {
      if(err.code !== "ENOENT") throw err;
    } finally { if (fd !== undefined) closeSync(fd); }
  });
}
