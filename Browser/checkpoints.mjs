import {createHash, randomUUID} from "node:crypto";
import {createReadStream, createWriteStream} from "node:fs";
import {mkdir, rename, readdir, lstat, realpath, unlink, writeFile, statfs} from "node:fs/promises";
import {join, resolve, relative, dirname, isAbsolute, sep} from "node:path";
import {execFile} from "node:child_process";
import {promisify} from "node:util";
import {Transform} from "node:stream";
import {pipeline} from "node:stream/promises";

const exec = promisify(execFile);
const missing = error => error?.code === "ENOENT";
function inside(file, root) {
  const part = relative(root, file);
  return part !== ".." && !part.startsWith(".." + sep) && !isAbsolute(part);
}

export function checkpoints(state, allowedRoots = ["/workspace", "/mnt"]) {
  const store = join(state, "changes");
  let turn;
  let chain = Promise.resolve();
  function serialize(action) {
    const result = chain.then(action);
    chain = result.catch(() => {});
    return result;
  }
  function begin() { turn = undefined; }
  async function beginFor(ctx) {
    if (turn) return turn;
    const root = await realpath(ctx.cwd);
    if (!allowedRoots.some(base => inside(root,base) && !(base === "/mnt" && root === base))) return;
    const id = randomUUID();
    await mkdir(join(store, "blobs"), {recursive:true});
    await mkdir(join(store, "turns"), {recursive:true});
    turn = {id, root, session:ctx.sessionManager.getSessionFile() || null, date:new Date().toISOString(), files:new Map(), shell:false};
    return turn;
  }
  async function safe(file, root) {
    if (!inside(file, root)) return false;
    try {
      const info = await lstat(file);
      return info.isFile() && inside(await realpath(file), root);
    } catch (error) {
      if (!missing(error)) throw error;
      let parent = dirname(file);
      while (inside(parent, root)) {
        try { return inside(await realpath(parent), root); }
        catch (error) { if (!missing(error)) throw error; }
        if (parent === root) break;
        parent = dirname(parent);
      }
      return false;
    }
  }
  async function snapshot(file, save) {
    const digest = createHash("sha256");
    let temp;
    try {
      if (save) {
        temp = join(store, "blobs", randomUUID() + ".partial");
        const tap = new Transform({transform(chunk,_,done) { digest.update(chunk); done(null,chunk); }});
        await pipeline(createReadStream(file),tap,createWriteStream(temp,{flags:"wx",mode:0o600}));
        const hash = digest.digest("hex");
        const destination = join(store,"blobs",hash);
        try { await lstat(destination); }
        catch (error) {
          if (!missing(error)) throw error;
          await rename(temp,destination); temp = null;
        }
        return hash;
      }
      for await (const bytes of createReadStream(file)) digest.update(bytes);
      return digest.digest("hex");
    } catch (error) { if (missing(error)) return null; throw error; }
    finally { if (temp) await unlink(temp).catch(()=>{}); }
  }
  async function list(root) {
    try {
      const {stdout} = await exec("git",["-C",root,"ls-files","--cached","--others","--exclude-standard","-z","--","."],{maxBuffer:32*1024*1024,env:{...process.env,GIT_CEILING_DIRECTORIES:dirname(root)}});
      return stdout.split("\0").filter(Boolean).map(path => resolve(root,path));
    } catch (error) { if (error.code !== 128 && !missing(error)) throw error; }
    const paths = [], directories = [root];
    while (directories.length) {
      const directory = directories.pop();
      for (const entry of await readdir(directory,{withFileTypes:true})) {
        const path = join(directory,entry.name);
        if (entry.name === ".git" || entry.isSymbolicLink()) continue;
        if (entry.isDirectory()) directories.push(path);
        else if (entry.isFile()) paths.push(path);
      }
    }
    return paths;
  }
  async function ensureCapacity(paths,root) {
    const disk = await statfs(store);
    const reserve = 16 * 1024 * 1024;
    const available = Math.max(0,Number(disk.bavail) * Number(disk.bsize) - reserve);
    let bytes = 0;
    for (const path of paths) {
      if (!inside(path,root)) continue;
      try {
        const info = await lstat(path);
        if (info.isFile()) bytes += info.size;
        if (bytes > available) throw Error("Not enough free space for the checkpoint");
      } catch (error) { if (!missing(error)) throw error; }
    }
  }
  async function before(event,ctx) {
    return serialize(async () => {
      const t = await beginFor(ctx);
      if (!t) return;
      const shell = event.toolName === "bash";
      const paths = shell ? (t.shell ? [] : await list(t.root)) : [resolve(t.root,event.input.path)];
      await ensureCapacity(paths,t.root);
      for (const path of paths) {
        if (!t.files.has(path) && await safe(path,t.root)) {
          t.files.set(path,{path,before:await snapshot(path,true),after:null});
        }
      }
      if (shell) t.shell = true;
    });
  }
  async function finish(ctx) {
    return serialize(async () => {
      const t = turn;
      if (!t) return;
      if (t.shell) {
        for (const path of await list(t.root)) {
          if (!t.files.has(path) && await safe(path,t.root)) t.files.set(path,{path,before:null,after:null});
        }
      }
      for (const item of t.files.values()) {
        if (await safe(item.path,t.root)) item.after = await snapshot(item.path,true);
      }
      const changed = [...t.files.values()].filter(item => item.before !== item.after);
      const report = {id:t.id,root:t.root,session:ctx?.sessionManager.getSessionFile() || t.session,date:t.date,files:changed};
      const target = join(store,"turns",t.id+".json");
      await writeFile(target+".partial",JSON.stringify(report),{mode:0o600});
      await rename(target+".partial",target);
    });
  }
  return {begin,before,finish};
}
