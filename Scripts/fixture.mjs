import assert from "node:assert/strict";
import { createServer } from "node:http";
import { once } from "node:events";
import { writeFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";
import { createHash } from "node:crypto";
import { gzipSync } from "node:zlib";

const galleryPackage = {
  name:"pocketpi-fixture-package", version:"1.2.3", description:"Adds a package-proof prompt to Pi.",
  keywords:["pi-package"], license:"MIT", pi:{prompts:["./prompts"]}
};

// A reproducible npm archive. Registry clients verify the SHA-512 over these bytes.
function promptArchive() {
  const chunks = [];
  const files = {
    "package/package.json":JSON.stringify(galleryPackage),
    "package/prompts/package-proof.md":"---\ndescription: Verify the installed package prompt\n---\nPackage proof.\n"
  };
  for (const [name,content] of Object.entries(files)) {
    const bytes = Buffer.from(content);
    const header = Buffer.alloc(512);
    header.write(name,0);
    header.write("0000644\0"+"0000000\0"+"0000000\0",100);
    header.write(bytes.length.toString(8).padStart(11,"0")+"\0"+"00000000000\0",124);
    header.fill(32,148,156);
    header.write("0",156);
    header.write("ustar\0"+"00",257);
    header.write(header.reduce((sum,value)=>sum+value,0).toString(8).padStart(6,"0")+"\0 ",148);
    chunks.push(header,bytes,Buffer.alloc((512-bytes.length%512)%512));
  }
  return gzipSync(Buffer.concat([...chunks,Buffer.alloc(1024)]));
}

export async function startFixture() {
  const ids = ["offline-test","preview-2","utility-1","archived-1","legacy-1"];
  let requests = 0;
  const archive = promptArchive();
  const packagePath = "/" + galleryPackage.name;
  const tarballPath = packagePath + "/-/" + galleryPackage.name + "-" + galleryPackage.version + ".tgz";
  const integrity = "sha512-" + createHash("sha512").update(archive).digest("base64");
  const endpoint = createServer((req, res) => {
    respond(req, res).catch(error => {
      console.error("Fixture rejected request:", error.message);
      if (!res.headersSent) res.writeHead(400, {"Content-Type":"application/json"});
      res.end(JSON.stringify({error:{message:error.message}}));
    });
  });
  async function respond(req, res) {
    if (req.method === "GET") {
      const address = new URL(req.url,"http://localhost");
      const registry = "http://127.0.0.1:" + endpoint.address().port;
      const published = "2026-01-01T00:00:00.000Z";
      if (address.pathname === "/-/v1/search") {
        const terms = (address.searchParams.get("text") ?? "").toLowerCase().replace(/keywords?:pi-package/g,"").trim();
        const candidates = terms.includes("malformed-release") ? [{...galleryPackage,name:"pocketpi-fixture-malformed-release",version:"1.2.3@invalid"}] : [galleryPackage];
        const matches = candidates.filter(item=>terms.split(/\s+/).every(term=>[item.name,item.description,"pi-package"].join(" ").toLowerCase().includes(term)));
        const objects = Number(address.searchParams.get("from") ?? 0) > 0 ? [] : matches.map(item=>({
          package:{...item,date:published,links:{npm:"https://www.npmjs.com/package/"+item.name}},score:{final:1}
        }));
        res.writeHead(200,{"Content-Type":"application/json"});
        res.end(JSON.stringify({objects,total:objects.length,time:published}));
        return;
      }
      if (address.pathname === packagePath || address.pathname === packagePath+"/"+galleryPackage.version || address.pathname === packagePath+"/latest") {
        const version = {...galleryPackage,dist:{tarball:registry+tarballPath,integrity,shasum:createHash("sha1").update(archive).digest("hex")}};
        const metadata = {...galleryPackage,"dist-tags":{latest:galleryPackage.version},versions:{[galleryPackage.version]:version},
          time:{created:published,modified:published,[galleryPackage.version]:published},readme:"# Fixture package\n\nAdds a package-proof prompt to Pi."};
        res.writeHead(200,{"Content-Type":"application/json"});
        res.end(JSON.stringify(address.pathname === packagePath ? metadata : version));
        return;
      }
      if (address.pathname === tarballPath) {
        res.writeHead(200,{"Content-Type":"application/octet-stream","Content-Length":archive.length});
        res.end(archive);
        return;
      }
      if (address.pathname.startsWith("/pocketpi-fixture-") || address.pathname.startsWith("/-/")) {
        res.writeHead(404,{"Content-Type":"application/json"});
        res.end(JSON.stringify({error:"Not found"}));
        return;
      }
      if (address.pathname === "/v1/models") {
        const authorized = req.headers.authorization === "Bearer fixture-only-key";
        res.writeHead(authorized ? 200 : 401,{"Content-Type":"application/json"});
        res.end(JSON.stringify(authorized ? {data:[{id:"ui-proof"}]} : {error:"Invalid fixture key"}));
        return;
      }
      if (address.pathname === "/search") {
        assert(["PocketPi native search","PocketPi search sources"].includes(address.searchParams.get("q")));
        assert.equal(address.searchParams.get("format"),"json");
        res.writeHead(200,{"Content-Type":"application/json"});
        res.end(JSON.stringify({results:[{title:"Search proof",url:"https://example.org/search-proof",content:"Native search reached its endpoint."}]}));
        return;
      }
      res.writeHead(200, {"Content-Type":"text/html;charset=utf-8"});
      // Exercise the interval between committing a document and finishing its contents.
      res.flushHeaders();
      await new Promise(resolve=>setTimeout(resolve,250));
      res.end('<!doctype html><title>Pi browser fixture</title><h1>Workspace preview</h1><label>Project<input id="project"></label><button onclick="document.querySelector(\'output\').textContent=document.querySelector(\'input\').value">Save</button><output></output><p><a href="#details">Page details</a></p><p id="details">Preview details</p>');
      return;
    }
    let raw = "";
    for await (const bytes of req) raw += bytes;
    const body = JSON.parse(raw);
    assert.equal(req.url, "/v1/chat/completions");
    assert.equal(req.headers.authorization, "Bearer test-only");
    assert(ids.includes(body.model));
    assert(body.tools.some(tool => tool.function.name === "write"));
    requests++;
    const history = body.messages;
    const latest = history.findLast(m => m.role === "user");
    const browserTask = JSON.stringify(latest.content).includes("Browse the fixture");
    const image = Array.isArray(latest.content) && latest.content.find(part => part.type === "image_url");
    let call, answer = "Finished.\n\n```swift\nlet proof = 42\n```";
    if (image) {
      const bytes = Buffer.from(image.image_url.url.split(",")[1],"base64");
      assert(image.image_url.url.startsWith("data:image/jpeg;base64,") && bytes[0] === 255 && bytes[1] === 216 && bytes.length > 100);
      answer = JSON.stringify(latest.content).includes("Caption proof") ? "Caption and photo received." : "Photo received.";
    } else if (JSON.stringify(latest.content).includes("Run the background command.")) {
      const reply = history.slice(history.lastIndexOf(latest)+1).find(m=>m.role==="tool");
      if (!reply) call = {id:"background1",name:"bash",args:{command:"sleep 42 && date +background-%s"}};
      else { assert(/background-\d+/.test(reply.content)); answer = "Background command complete."; }
    } else if (JSON.stringify(latest.content).includes("Search the index")) {
      assert(body.tools.some(t=>t.function.name==="web_search"));
      const replies = history.slice(history.lastIndexOf(latest)+1).filter(m=>m.role==="tool");
      if (replies.length < 2) {
        call = {id:"search"+(replies.length+1),name:"web_search",args:{query:replies.length ? "PocketPi search sources" : "PocketPi native search",count:3}};
      } else if (replies.length === 2) {
        call = {id:"index-proof",name:"bash",args:{command:"printf mixed-activity-proof"}};
      } else {
        assert(replies.slice(0,2).every(reply=>JSON.parse(reply.content).results[0].title==="Search proof"));
        assert(replies[2].content.includes("mixed-activity-proof"));
        answer = "Native search verified.";
      }
    } else if (JSON.stringify(latest.content).includes("Model identity")) {
      answer = "Serving " + body.model;
    } else if (JSON.stringify(latest.content).includes("Canvas event canvas-fixture")) {
      const tools = history.slice(history.findLastIndex(m => m.role === "user")+1).filter(m=>m.role==="tool");
      if(!tools.length) {
        assert(JSON.stringify(latest.content).includes("count"));
        call = {id:"canvas-update",name:"write",args:{path:".pocketpi/canvas/index.html",
          content:"<!doctype html><meta name='viewport' content='width=device-width'><h1>Live dashboard updated</h1><button onclick='window.pocketpi.emit(\"canvas-fixture\",{count:2})'>Update dashboard</button><button onclick='window.pocketpi.prompt(\"Canvas follow-up proof\")'>Ask a follow-up</button>"}};
      } else { answer = "Updated the live dashboard."; }
    } else if (JSON.stringify(latest.content).includes("Canvas follow-up proof")) {
      answer = "Canvas callback reached Pi.";
    } else if (browserTask) {
      assert(body.tools.some(t => t.function.name === "browser"));
      const last = history.findLastIndex(m => m.role === "user");
      const results = history.slice(last+1).filter(m => m.role === "tool");
      const actions = ["open","snapshot","fill","click","snapshot"];
      if (results.length < actions.length) {
        const action = actions[results.length];
        const args = {action};
        if (action === "open") args.url = "http://localhost:" + endpoint.address().port + "/preview";
        if (action === "fill" || action === "click") {
          const snap = JSON.parse(results[1].content);
          const target = action === "fill" ? 'input "Project"' : 'button "Save"';
          const ref = snap.content.split("\n").find(s => s.trimStart().startsWith(target))?.match(/ref=(@\d+)/)?.[1];
          assert(ref, "Missing " + target + " in WebKit snapshot: " + snap.content);
          Object.assign(args,{document:snap.document,ref});
          if (action === "fill") args.text = "Browser proof";
        }
        call = {id:"web"+results.length,name:"browser",args};
      } else {
        assert(JSON.parse(results.at(-1).content).text.includes("Browser proof"));
        answer = Array.from({length:18},(_,i) => "Browser step " + (i+1) + " completed.").join("\n\n") + "\n\nBrowser verified.";
      }
    } else if (!history.some(m => m.role === "tool")) {
      call = {id:"file1",name:"write",args:{path:"result.txt",content:"Pi wrote this."}};
    } else assert(history.some(m => m.role === "tool"));
    const delta = call ? {role:"assistant",tool_calls:[{index:0,id:call.id,type:"function",
      function:{name:call.name,arguments:JSON.stringify(call.args)}}]} : {role:"assistant",content:answer};
    res.writeHead(200, {"Content-Type":"text/event-stream"});
    for (const [d, finish] of [[delta,null],[{},call ? "tool_calls" : "stop"]]) {
      res.write("data: " + JSON.stringify({id:"fixture",object:"chat.completion.chunk",model:body.model,
        choices:[{index:0,delta:d,finish_reason:finish}]}) + "\n\n");
    }
    res.end("data: [DONE]\n\n");
  }
  endpoint.listen(Number(process.env.POCKETPI_FIXTURE_PORT || 0), "127.0.0.1");
  await once(endpoint,"listening");
  const customModels = JSON.stringify({providers:{fixture:{
    name:"Workbench",baseUrl:"http://127.0.0.1:" + endpoint.address().port + "/v1",api:"openai-completions",authHeader:true,
    models:ids.map(id=>({id,reasoning:false,input:id === "utility-1" ? ["text"] : ["text","image"]}))}}});
  return {endpoint, customModels, requests:() => requests};
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const {customModels} = await startFixture();
  await writeFile(process.argv[2], customModels);
}
