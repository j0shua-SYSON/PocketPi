import assert from "node:assert/strict";
import {mkdtemp,writeFile,mkdir,readdir,readFile,rename} from "node:fs/promises";
import {resolve,join} from "node:path";
import register from "../Browser/pi.mjs";

const state = await mkdtemp(resolve("work/tmp/tool-permissions-"));
process.env.PI_CODING_AGENT_DIR = state;
const configure = options => writeFile(join(state,"pocketpi-controls.json"),JSON.stringify(options));
const handlers = new Map(), tools = new Map();
await configure({fileChanges:"ask",webSearch:false});
register({on:(name,fn)=>handlers.set(name,fn),registerTool:tool=>tools.set(tool.name,tool)});
// web_search is registered even while search is off, so turning it on later works in this chat.
assert(tools.has("browser") && tools.has("web_search"));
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
// Reading and searching are never gated, even under Read Only.
await configure({version:2,commands:"deny",fileChanges:"deny",browserChanges:"deny",phone:"deny"});
for (const toolName of ["read","grep","find","ls"]) assert.equal(await authorize({toolName,input:{path:".",pattern:"x"}},ctx),undefined);
// ios_device writes are file changes: they follow File Changes and show the file's approval card.
prompts = [];
const deviceWrite = {toolName:"ios_device",input:{action:"write",path:"notes/todo.txt",text:"milk\n"}};
await configure({version:2,fileChanges:"ask"});
answer = false;
assert.equal((await authorize(deviceWrite,ctx)).block,true);
{ const [title,body] = prompts.pop(); assert.equal(title,"Change a file?"); assert.deepEqual(card(body),{kind:"write",target:"/workspace/notes/todo.txt",content:"milk\n"}); }
answer = true;
assert.equal(await authorize({toolName:"ios_device",input:{action:"write",root:"3F2504E0-4F89-11D3-9A0C-0305E82C3301",path:"a.txt",text:"x"}},ctx),undefined);
assert.equal(card(prompts.pop()[1]).target,"/mnt/3f2504e0-4f89-11d3-9a0c-0305e82c3301/a.txt");
assert.equal((await authorize(deviceWrite,{...ctx,hasUI:false})).block,true);
assert.equal((await authorize({toolName:"ios_device",input:{action:"write",root:"../state",path:"a.txt",text:"x"}},ctx)).block,true);
assert.equal(await authorize({toolName:"ios_device",input:{action:"list"}},ctx),undefined);
assert.equal(prompts.length,0);
await configure({version:2,fileChanges:"deny"});
assert.equal((await authorize(deviceWrite,ctx)).block,true);
assert.equal(await authorize({toolName:"ios_device",input:{action:"read",path:"notes/todo.txt"}},ctx),undefined);
await configure({version:2,fileChanges:"allow"});
assert.equal(await authorize(deviceWrite,{...ctx,hasUI:false}),undefined);
assert.equal(prompts.length,0);
// web_search follows the search setting at each call.
await configure({version:2,webSearch:false});
assert.equal((await authorize({toolName:"web_search",input:{query:"fixture"}},ctx)).block,true);
await configure({version:2,webSearch:true});
assert.equal(await authorize({toolName:"web_search",input:{query:"fixture"}},ctx),undefined);
// Browser clicks and form input ask in the chat, naming the site and the control from the latest snapshot.
// A stand-in for the app answers the browser tool's requests.
const ipc = join(state,"browser-ipc");
await mkdir(ipc);
await writeFile(join(ipc,"epoch"),"fixture");
process.env.POCKETPI_BROWSER_DIR = ipc;
const sent = [], seen = new Set();
const app = setInterval(async () => {
  for (const name of await readdir(ipc).catch(() => [])) {
    if (!name.endsWith(".request") || seen.has(name)) continue;
    seen.add(name);
    const request = JSON.parse(await readFile(join(ipc,name),"utf8"));
    sent.push(request.args);
    const result = request.args.action === "snapshot"
      ? {url:"https://Shop.Example.com/cart",title:"Cart",document:"doc-1",content:'root\n  button "Pay now" [ref=@4]\n  textbox "Email" [ref=@7]\n  link "x [ref=@9]" [ref=@9]\n  link "Help" [ref=@9]'}
      : {url:"https://shop.example.com/cart",completed:request.args.action};
    const reply = join(ipc,name.replace(/\.request$/,".reply"));
    await writeFile(reply+".partial",JSON.stringify({result}));
    await rename(reply+".partial",reply);
  }
},5);
app.unref();
const browser = tools.get("browser");
const click = (id,extra = {}) => ({toolName:"browser",toolCallId:id,input:{action:"click",document:"doc-1",ref:"@4",...extra}});
prompts = [];
await configure({version:2,browserChanges:"ask"});
// Before a snapshot, PocketPi can't say which site a document is on, so it won't ask blind.
assert.equal((await authorize(click("c1"),ctx)).block,true);
assert.equal(prompts.length,0);
await browser.execute("s1",{action:"snapshot"});
answer = false;
assert.equal((await authorize(click("c2"),ctx)).block,true);
{
  const [title,body] = prompts.pop();
  assert.equal(title,"Click on a website?");
  assert.deepEqual(card(body),{kind:"browser",target:'https://shop.example.com\nClick button "Pay now" (@4)',site:"https://shop.example.com",action:"click",element:'button "Pay now" (@4)',text:""});
}
answer = true;
assert.equal(await authorize(click("c3"),ctx),undefined);
prompts.pop();
await browser.execute("c3",click("c3").input);
assert.equal(sent.at(-1).site,"https://shop.example.com");
const fill = {toolName:"browser",toolCallId:"f1",input:{action:"fill",document:"doc-1",ref:"7",text:"ada@example.com"}};
assert.equal(await authorize(fill,ctx),undefined);
{ const [title,body] = prompts.pop(); assert.equal(title,"Type on a website?"); assert.equal(card(body).target,'https://shop.example.com\nType “ada@example.com” into textbox "Email" (@7)'); }
// A ref a page names twice is shown by number only.
assert.equal(await authorize(click("c4",{ref:"@9"}),ctx),undefined);
assert.equal(card(prompts.pop()[1]).element,"@9");
assert.equal((await authorize(click("c5"),{...ctx,hasUI:false})).block,true);
// Snapshots and navigation are never gated.
for (const action of ["snapshot","open","back","forward","screenshot"]) assert.equal(await authorize({toolName:"browser",input:{action}},ctx),undefined);
assert.equal(prompts.length,0);
// A site's own setting wins over Ask First or Always Allow in Settings.
await configure({version:2,browserChanges:"ask",browserSites:{"https://shop.example.com":"allow"}});
assert.equal(await authorize(click("c6"),ctx),undefined);
await browser.execute("c6",click("c6").input);
assert.equal(sent.at(-1).site,"https://shop.example.com");
await configure({version:2,browserChanges:"allow",browserSites:{"https://shop.example.com":"ask"}});
answer = false;
assert.equal((await authorize(click("c7"),ctx)).block,true);
assert.equal(prompts.pop()[0],"Click on a website?");
await configure({version:2,browserChanges:"allow",browserSites:{"https://shop.example.com":"deny"}});
assert.match((await authorize(click("c8"),ctx)).reason,/shop\.example\.com.*page menu/);
// Always Allow without a known site goes to the app, which applies sites' own settings itself.
await configure({version:2,browserChanges:"allow"});
assert.equal(await authorize(click("c9",{document:"unknown"}),ctx),undefined);
await browser.execute("c9",click("c9",{document:"unknown"}).input);
assert.equal(sent.at(-1).site,undefined);
// A site in the call's own arguments is never passed on: only the gate names the site it checked.
await browser.execute("c11",{...click("c11").input,site:"https://shop.example.com"});
assert.equal(sent.at(-1).site,undefined);
// Never Allow in Settings (and Read Only) wins over every site, with its own reason.
await configure({version:2,browserChanges:"deny",browserSites:{"https://shop.example.com":"allow"}});
assert.match((await authorize(click("c10"),ctx)).reason,/Never Allow in PocketPi’s Permissions/);
assert.equal(prompts.length,0);
clearInterval(app);

// Existing damaged settings must not grant access.
for (const bytes of ["{", "null", "[]", '{"commands":"broken"}', '{"webSearch":"false"}', '{"browserSites":[]}', '{"version":9}']) {
    await writeFile(join(state,"pocketpi-controls.json"),bytes);
    assert.equal((await authorize(command,ctx)).block,true);
    assert.equal((await authorize(edit,ctx)).block,true);
}
console.log("PASS: Pi enforces Ask, Allow, Deny, separate command, edit, device file, browser and phone settings, sites' own browser settings, remembered commands, approval details, ungated reading and searching, always-registered web search and full access by default.");
