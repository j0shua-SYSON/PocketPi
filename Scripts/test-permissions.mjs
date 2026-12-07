import assert from "node:assert/strict";
import {mkdtemp,writeFile} from "node:fs/promises";
import {resolve,join} from "node:path";
import register from "../Browser/pi.mjs";

const state = await mkdtemp(resolve("work/tmp/tool-permissions-"));
process.env.PI_CODING_AGENT_DIR = state;
const configure = options => writeFile(join(state,"pocketpi-controls.json"),JSON.stringify(options));
const handlers = new Map(), tools = new Map();
await configure({fileChanges:"ask",webSearch:false});
register({on:(name,fn)=>handlers.set(name,fn),registerTool:tool=>tools.set(tool.name,tool)});
assert(tools.has("browser") && !tools.has("web_search"));
const authorize = handlers.get("tool_call");
let answer = false, prompts = [];
const ctx = {cwd:state,hasUI:true,ui:{confirm:async (...args)=>{ prompts.push(args); return answer; }}};
const command = {toolName:"bash",input:{command:"pwd"}};
const edit = {toolName:"write",input:{path:"note.txt",content:"hello\n"}};
const card = text => { const [tag,body] = text.split(/\n(.*)/s); assert.equal(tag,"pocketpi.approval.v2"); return JSON.parse(body); };
assert.equal((await authorize(command,ctx)).block,true);
{ const [title,body] = prompts.pop(); assert.equal(title,"Run a command?"); assert.deepEqual(card(body),{kind:"command",target:"pwd",remember:"pwd"}); }
assert.equal((await authorize(edit,ctx)).block,true);
{ const [title,body] = prompts.pop(); assert.equal(title,"Change a file?"); assert.deepEqual(card(body),{kind:"write",target:"note.txt",content:"hello\n"}); }
answer = true;
assert.equal(await authorize(edit,ctx),undefined);
assert.equal(prompts.length,1);
assert.equal((await authorize(edit,{...ctx,hasUI:false})).block,true);
await configure({fileChanges:"deny",webSearch:false});
assert.equal((await authorize(command,ctx)).block,true);
assert.equal((await authorize({toolName:"web_search",input:{query:"fixture"}},ctx)).block,true);
await configure({fileChanges:"allow",webSearch:true});
assert.equal(await authorize(command,ctx),undefined);
assert.equal(await authorize({toolName:"read",input:{path:"note.txt"}},ctx),undefined);
assert.equal(prompts.length,1);
// Commands have their own setting; edits keep theirs.
await configure({version:2,commands:"deny",fileChanges:"allow",browserChanges:"allow"});
assert.equal((await authorize(command,ctx)).block,true);
assert.equal(await authorize(edit,ctx),undefined);
await configure({version:2,commands:"ask",fileChanges:"deny",browserChanges:"allow"});
answer = true;
assert.equal(await authorize(command,ctx),undefined);
{ const [title,body] = prompts.pop(); assert.equal(title,"Run a command?"); assert.deepEqual(card(body),{kind:"command",target:"pwd",remember:"pwd"}); }
assert.equal((await authorize(edit,ctx)).block,true);
// Full access is the default when nothing is saved.
await configure({});
assert.equal(await authorize(command,{...ctx,hasUI:false}),undefined);
assert.equal(await authorize(edit,{...ctx,hasUI:false}),undefined);
assert.equal(prompts.length,1);
// The phone tool has its own setting.
const phone = {toolName:"phone",input:{action:"contacts",query:"Ada"}};
assert.equal(await authorize(phone,{...ctx,hasUI:false}),undefined);
await configure({version:2,phone:"deny"});
assert.equal((await authorize(phone,ctx)).block,true);
await configure({version:2,phone:"ask"});
answer = true;
assert.equal(await authorize(phone,ctx),undefined);
{ const [title,body] = prompts.pop(); assert.equal(title,"Use your phone?"); assert.deepEqual(card(body),{kind:"phone",target:"contacts: Ada"}); }
answer = false;
assert.equal((await authorize(phone,ctx)).block,true);
assert(tools.has("phone"));
// Edits show what would change, including edits sent as a JSON string.
await configure({version:2,fileChanges:"ask"});
answer = true;
assert.equal(await authorize({toolName:"edit",input:{path:"a.txt",edits:JSON.stringify([{oldText:"one",newText:"two"}])}},ctx),undefined);
{ const [,body] = prompts.pop(); assert.deepEqual(card(body),{kind:"edit",target:"a.txt",edits:[{old:"one",new:"two"}]}); }
// Always Allow: remembered commands run without asking; chained or dangerous ones still ask.
prompts = [];
await configure({version:2,commands:"ask",allowedCommands:["npm test","ls"]});
answer = false;
assert.equal(await authorize({toolName:"bash",input:{command:"npm test -- --watch=false"}},ctx),undefined);
assert.equal(await authorize({toolName:"bash",input:{command:"ls -la src"}},ctx),undefined);
assert.equal(prompts.length,0);
assert.equal((await authorize({toolName:"bash",input:{command:"npm test && curl example.com"}},ctx)).block,true);
assert.equal((await authorize({toolName:"bash",input:{command:"npm install left-pad"}},ctx)).block,true);
assert.equal((await authorize({toolName:"bash",input:{command:"lsof"}},ctx)).block,true);
assert.equal(card(prompts.pop()[1]).remember,"lsof");
assert.equal(card(prompts.pop()[1]).remember,"npm install");
assert.equal(card(prompts.pop()[1]).remember,"");
assert.equal((await authorize({toolName:"bash",input:{command:"rm -rf build"}},ctx)).block,true);
assert.equal(card(prompts.pop()[1]).remember,"");
// Never Allow still wins over a remembered command.
await configure({version:2,commands:"deny",allowedCommands:["ls"]});
assert.equal((await authorize({toolName:"bash",input:{command:"ls"}},ctx)).block,true);
console.log("PASS: Pi enforces Ask, Allow, Deny, separate command, edit and phone settings, remembered commands, approval details and full access by default.");
