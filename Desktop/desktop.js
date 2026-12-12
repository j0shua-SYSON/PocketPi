"use strict";

const $ = id => document.getElementById(id);
const el = (tag, cls, text) => {
  const node = document.createElement(tag);
  if (cls) node.className = cls;
  if (text != null) node.textContent = text;
  return node;
};
const paths = {
  left:"M9 4v16M4 4h16a1 1 0 0 1 1 1v14a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1Z",
  right:"M15 4v16M4 4h16a1 1 0 0 1 1 1v14a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1Z",
  new:"M13 4H5a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2h13a2 2 0 0 0 2-2v-8M9 15l1-4 9-9 3 3-9 9-4 1Z",
  search:"M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0Zm-2 5 6 6",
  folder:"M3 19V5h7l2 3h9v11ZM3 10h18",
  device:"M6 3q0-1 1-1h10q1 0 1 1v18q0 1-1 1H7q-1 0-1-1ZM11 19h2",
  logout:"M10 4H4v16h6m-1-8h12m-5-5 5 5-5 5",
  send:"M12 21V4M5 11l7-7 7 7", stop:"M5 5h14v14H5z", chevron:"m6 9 6 6 6-6",
  up:"m6 15 6-6 6 6", down:"M12 3v17M5 13l7 7 7-7", close:"M6 6l12 12M6 18 18 6",
  diff:"M3 3h18v18H3zM7 9h6M10 6v6m2 4h5", terminal:"M3 5h18v14H3zm4 4 3 3-3 3m6 0h4",
  activity:"M2 12h5l3-8 4 16 3-8h5", list:"M8 6h13M8 12h13M8 18h13M3 6h1M3 12h1M3 18h1",
  copy:"M8 8h12v13H8zM4 16V3h11", chat:"M3 5h18v12H9l-5 4v-4H3z",
  file:"M6 3h8l5 5v13H6zm8 0v6h5", pin:"m8 3 8 0-1 7 4 4H5l4-4zM12 14v7"
};
function icon(name) {
  const ns = "http://www.w3.org/2000/svg", svg = document.createElementNS(ns, "svg");
  const path = document.createElementNS(ns, "path");
  path.setAttribute("d", paths[name]);
  for (const [key, value] of Object.entries({viewBox:"0 0 24 24",fill:"none",stroke:"currentColor",
    "stroke-width":1.75,"stroke-linecap":"round","stroke-linejoin":"round","aria-hidden":"true"})) svg.setAttribute(key,value);
  svg.append(path);
  return svg;
}
for (const node of document.querySelectorAll("[data-icon]")) {
  node.prepend(icon(node.dataset.icon));
  if (node.ariaLabel) node.title = node.ariaLabel;
}
function row(text, action, symbol) {
  const button = el("button", "row");
  if (symbol) button.append(icon(symbol));
  button.append(el("span", "", text));
  button.title = text;
  button.onclick = action;
  return button;
}
async function copy(text, button) {
  try {
    if (navigator.clipboard?.writeText) await navigator.clipboard.writeText(text);
    else {
      // LAN HTTP connections don't usually get the async Clipboard API.
      const field = el("textarea", "clipboard"), previous = document.activeElement;
      document.body.append(field);
      field.value = text;
      field.select();
      try { if (!document.execCommand("copy")) throw Error(); }
      finally { field.remove(); previous?.focus({preventScroll:true}); }
    }
    const label = button.querySelector("span");
    label.textContent = "Copied";
    setTimeout(() => label.textContent = "Copy", 1400);
  } catch { warn("Copy unavailable here. Select the text and copy it manually."); }
}
function copyButton(text) {
  const button = el("button","copy");
  button.append(icon("copy"), el("span","","Copy"));
  button.onclick = e => { e.preventDefault(); copy(text,button); };
  return button;
}

// A small Markdown subset. Treat every model and tool string as data, including HTML.
function inline(node,text) {
  const pattern = /`([^`\n]+)`|\*\*([^*\n]+)\*\*|\[([^\]\n]{1,300})\]\((https?:\/\/[^\s)]+)\)|(https?:\/\/[^\s<>"']+)/gi;
  let start = 0;
  for (const match of text.matchAll(pattern)) {
    node.append(text.slice(start,match.index));
    const [,code,bold,label,url,bare] = match;
    if (code || bold) node.append(el(code ? "code" : "strong","",code || bold));
    else {
      const a = el("a","",label || bare);
      a.href = url || bare;
      a.target = "_blank";
      a.rel = "noopener noreferrer";
      node.append(a);
    }
    start = match.index + match[0].length;
  }
  node.append(text.slice(start));
}
function markdown(parent, text) {
  let fence, language, list, paragraph;
  const lines = [];
  function renderCode() {
    const source = lines.join("\n"), details = el("details","code");
    const summary = el("summary","",language || "Code");
    const button = copyButton(source);
    button.classList.add("push");
    summary.append(button);
    details.append(summary,el("pre","",source));
    parent.append(details);
    lines.length = 0;
    fence = null;
  }
  for (const line of text.split(/\r?\n/)) {
    const match = line.match(/^\s*(`{3,}|~{3,})(.*)$/);
    if (fence) {
      if (match && match[1].startsWith(fence) && !match[2].trim()) renderCode();
      else lines.push(line);
      continue;
    }
    const heading = line.match(/^(#{1,6})\s+(.+)/);
    const item = line.match(/^\s*([-+*]|\d+\.)\s+(.+)/);
    if (!item) list = null;
    if (match || heading || item || !line.trim() || line.startsWith("> ")) paragraph = null;
    if (match) { fence = match[1]; language = match[2].trim().slice(0,60); }
    else if (item) {
      const type = item[1].length > 1 ? "ol" : "ul";
      if (list?.localName !== type) { list = el(type); parent.append(list); }
      const li = el("li");
      inline(li,item[2]);
      list.append(li);
    } else if (heading || line.startsWith("> ")) {
      const block = el(heading ? "h"+Math.min(4,heading[1].length+1) : "blockquote");
      inline(block,heading ? heading[2] : line.slice(2));
      parent.append(block);
    } else if (line.trim()) {
      if (!paragraph) { paragraph = el("p"); parent.append(paragraph); }
      else paragraph.append(el("br"));
      inline(paragraph,line);
    }
  }
  if (fence) renderCode();
}

function message(line) {
  const article = el("article",line.kind);
  if (line.kind === "activity") {
    const details = el("details");
    const count = line.steps.length;
    const summary = el("summary","",count === 1 ? line.steps[0].label : count + " actions");
    if (line.steps.some(step => step.failed)) summary.append(el("span","warn","· Error"));
    details.append(summary);
    for (const step of line.steps) {
      const node = el("div",step.failed ? "step warn" : "step",""+step.label);
      node.append(el("small","",step.detail));
      details.append(node);
    }
    article.append(details);
  } else if (line.kind === "assistant") {
    const author = el("div","author","Pi");
    const logo = el("img");
    logo.src = "/mark.svg";
    logo.alt = "";
    author.prepend(logo);
    const content = el("div");
    markdown(content,line.text);
    article.append(author,content,copyButton(line.text));
  } else article.textContent = line.text || (line.kind === "user" ? "Attachment" : "");
  return article;
}
const transcript = $("transcript"), log = $("log"), promptBox = $("prompt");
let state, online = false, posting = false, source, reconnect, attempt = 0;
let matches = [], matchIndex = 0, atEnd = true, models = [];
const drafts = new Map(), rows = new Map(), signatures = new Map();
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
function jump(id,expand = false) {
  const article = rows.get(String(id))?.node;
  if (!article) return;
  if (expand) for (const details of article.querySelectorAll("details")) details.open = true;
  atEnd = false;
  article.scrollIntoView({block:"center",behavior:reducedMotion.matches ? "instant" : "smooth"});
  if (!reducedMotion.matches) article.animate([{opacity:.45},{opacity:1}],{duration:360});
  hideFloating();
}
function bottom() {
  atEnd = true;
  transcript.scrollTop = transcript.scrollHeight;
  $("latest").hidden = true;
}
transcript.onscroll = () => {
  atEnd = transcript.scrollHeight - transcript.clientHeight - transcript.scrollTop < 52;
  $("latest").hidden = atEnd;
};
$("latest").onclick = bottom;
new ResizeObserver(() => { if (atEnd) bottom(); }).observe(transcript);
function changed(key, value) {
  const signature = JSON.stringify(value);
  if (signatures.get(key) === signature) return false;
  signatures.set(key,signature);
  return true;
}
function renderLog() {
  const lines = state.lines.slice();
  if (state.live) lines.push({kind:"assistant",id:"live",text:state.live});
  $("intro").hidden = !!lines.length || state.busy || !state.ready || state.switching;
  const visible = new Set(lines.map(line => String(line.id)));
  const anchor = !atEnd && [...log.children].find(n => n.getBoundingClientRect().bottom > transcript.getBoundingClientRect().top);
  const top = anchor && anchor.getBoundingClientRect().top;
  for (const [id,item] of rows) {
    if (!visible.has(id)) { item.node.remove(); rows.delete(id); }
  }
  let cursor = log.firstChild;
  for (const line of lines) {
    const key = String(line.id), old = rows.get(key), signature = JSON.stringify(line);
    let node = old?.node;
    if (old?.signature !== signature) {
      const selected = getSelection();
      if (!node || !selected || selected.isCollapsed || !selected.containsNode(node,true)) {
        const replacement = message(line);
        if (node) {
          const open = [...node.querySelectorAll("details")].map(d => d.open);
          replacement.querySelectorAll("details").forEach((d,i) => d.open = !!open[i]);
          if (cursor === node) cursor = replacement;
          node.replaceWith(replacement);
        }
        node = replacement;
        rows.set(key,{node,signature});
      }
    }
    if (node !== cursor) log.insertBefore(node,cursor);
    cursor = node.nextSibling;
  }
  if (atEnd) bottom();
  else if (anchor?.isConnected) transcript.scrollTop += anchor.getBoundingClientRect().top - top;
  if (!$("findBar").hidden) findMatches(false);
}
document.addEventListener("selectionchange",() => {
  if (state && getSelection()?.isCollapsed && state.busy) renderLog();
});
function findMatches(scroll) {
  for (const entry of rows.values()) entry.node.classList.remove("matched");
  const term = $("find").value.trim().toLowerCase();
  matches = term ? [...rows].filter(([,item]) => item.node.textContent.toLowerCase().includes(term)) : [];
  if (matchIndex >= matches.length) matchIndex = 0;
  $("count").textContent = term ? (matches.length ? matchIndex+1 : 0)+" / "+matches.length : "";
  $("next").disabled = $("prev").disabled = !matches.length;
  if (matches.length) {
    const [id,item] = matches[matchIndex];
    item.node.classList.add("matched");
    if (scroll) jump(id,true);
  }
}
function showFind(open) {
  $("findBar").hidden = !open;
  $("find").value = "";
  findMatches(false);
  if (open) $("find").focus();
  else transcript.focus();
}
$("toggleFind").onclick = () => showFind($("findBar").hidden);
$("closeFind").onclick = () => showFind(false);
$("find").oninput = () => { matchIndex = 0; findMatches(true); };
function cycle(direction) {
  if (!matches.length) return;
  matchIndex = (matchIndex + matches.length + direction) % matches.length;
  findMatches(true);
}
$("next").onclick = () => cycle(1);
$("prev").onclick = () => cycle(-1);
$("find").onkeydown = e => { if (e.key === "Enter") cycle(e.shiftKey ? -1 : 1); };

const compact = matchMedia("(max-width:850px)"), narrow = matchMedia("(max-width:1120px)");
let left = !compact.matches, right = !narrow.matches;
function panes() {
  $("left").hidden = !left;
  $("right").hidden = !right;
  $("left").classList.toggle("floating",compact.matches);
  $("right").classList.toggle("floating",narrow.matches);
  $("showChats").hidden = left && !compact.matches;
  $("toggleInfo").setAttribute("aria-expanded",String(right));
  const modal = left && compact.matches || right && narrow.matches;
  $("shade").hidden = !modal;
  $("main").inert = modal;
  $("left").inert = modal && right;
  if (modal) (left && compact.matches ? $("hideChats") : $("hideInfo")).focus();
}
function hideFloating() {
  if (compact.matches) left = false;
  if (narrow.matches) right = false;
  panes();
}
function showChats() {
  left = true;
  if (narrow.matches) right = false;
  panes();
}
compact.onchange = () => { left = !compact.matches; panes(); };
narrow.onchange = () => { right = !narrow.matches; panes(); };
$("showChats").onclick = showChats;
$("hideChats").onclick = () => { left = false; panes(); $("showChats").focus(); };
$("hideInfo").onclick = () => { right = false; panes(); $("toggleInfo").focus(); };
$("toggleInfo").onclick = () => { right = !right; if (compact.matches) left = false; panes(); };
$("shade").onclick = hideFloating;
panes();

const note = text => el("p","note",text);
function renderChats() {
  if (!state) return;
  const list = $("chats"), term = $("search").value.toLowerCase().trim();
  const chats = (state.chats || []).slice();
  if (!chats.some(c => c.active)) chats.unshift({active:true,title:state.title});
  if (!changed("chats",[term,chats,state.access])) return;
  list.replaceChildren();
  for (const pinned of [true,false]) {
    const group = chats.filter(chat => !!chat.pinned === pinned && chat.title.toLowerCase().includes(term));
    if (!group.length) continue;
    list.append(el("h2","",!state.access ? "Current chat" : pinned ? "Pinned" : "Recent chats"));
    for (const chat of group) {
      const button = row(chat.title || "Untitled chat",() => {
        if (!chat.active) action("open",{id:chat.id});
        hideFloating();
      },pinned ? "pin" : "chat");
      if (chat.active) button.setAttribute("aria-current","true");
      list.append(button);
    }
  }
  if (!list.children.length) list.append(note("No matching chats."));
  if (!state.access) list.append(note("Turn on Workspace Controls in Pocket Server to browse this folder’s chats and choose models."));
}
$("search").oninput = () => { renderChats(); controls(); };
$("search").onkeydown = e => {
  if (e.key === "Enter") $("chats").querySelector("button:not(:disabled)")?.click();
};
function inspector() {
  const {busy,ready,waiting,model,effort,input,output,percent,files,lines} = state;
  $("status").textContent = !online ? "Offline" : !ready ? "Starting" : waiting ? "Waiting" : state.stopping ? "Stopping" : busy ? "Working" : "Ready";
  if (changed("usage",[model,effort,input,output,percent])) {
    $("metrics").replaceChildren();
    for (const [name,value] of [["Model",model],["Thinking",effort],["Input tokens",input],["Output tokens",output]]) {
      if (value == null || value === "") continue;
      const term = el("dd","",value.toLocaleString());
      term.title = term.textContent;
      $("metrics").append(el("dt","",name),term);
    }
    $("usage").hidden = !Number.isFinite(percent);
    if (Number.isFinite(percent)) {
      $("context").value = percent;
      $("usage").querySelector("span").textContent = Math.round(percent) + "%";
    }
  }
  if (changed("files",files || [])) {
    $("changes").hidden = !files?.length;
    $("files").replaceChildren();
    for (const path of files || []) {
      const button = row(path,() => {
        promptBox.setRangeText(path,promptBox.selectionStart,promptBox.selectionEnd,"end");
        hideFloating();
        promptBox.focus();
        resize();
      },"file");
      button.title = "Insert path into message · " + path;
      $("files").append(button);
    }
  }
  const actions = lines.flatMap(line => (line.steps || []).map(step => ({...step,id:line.id})));
  if (changed("steps",[actions,busy,state.status])) {
    $("steps").replaceChildren();
    for (const [index,step] of actions.slice(-12).reverse().entries()) {
      const button = row(step.label + (step.detail ? " · " + step.detail : ""),() => jump(step.id,true));
      if (step.failed) button.classList.add("warn");
      else if (index === 0 && busy) button.classList.add("active");
      $("steps").append(button);
    }
    if (!actions.length) $("steps").append(note(busy ? state.status || "Pi is working…" : "Tool calls appear here as Pi works."));
  }
  const prompts = lines.filter(line => line.kind === "user");
  if (changed("outline",[prompts,state.earlier])) {
    $("outline").replaceChildren();
    for (const [i,turn] of prompts.entries()) {
      const button = row(turn.text || "Attachment",() => jump(turn.id));
      button.prepend(el("small","",String(i+1).padStart(2,"0")));
      $("outline").append(button);
    }
    if (!prompts.length) $("outline").append(note("Jump to a message from here once you start chatting."));
    if (state.earlier) $("outline").append(note("Showing the latest 80 entries. Earlier messages are available on your device."));
  }
}
function controls() {
  if (!state) return;
  const enabled = online && !posting;
  const change = enabled && state.canSwitch;
  $("newChat").disabled = !change;
  for (const b of $("chats").querySelectorAll("button")) b.disabled = !change && !b.hasAttribute("aria-current");
  $("model").disabled = !change;
  $("effort").disabled = !change;
  $("thinking").hidden = !state.access || !state.levels?.length;
  $("send").disabled = !enabled || !state.canSend || !promptBox.value.trim();
  $("stop").hidden = $("queue").hidden = !state.busy;
  $("stop").disabled = !enabled || state.stopping;
  $("disconnect").disabled = posting || !online;
  promptBox.disabled = state.switching;
}
function resize() {
  promptBox.style.height = "auto";
  promptBox.style.height = promptBox.scrollHeight+"px";
  controls();
}
function warn(text) {
  $("alert").textContent = text;
  $("alert").hidden = !text;
}
function render(next) {
  const switched = state?.session !== next.session;
  if (switched) {
    if (state) {
      if (promptBox.value) drafts.set(state.session,promptBox.value);
      else drafts.delete(state.session);
    }
    promptBox.value = drafts.get(next.session) || "";
    $("mode").value = "steer";
    log.replaceChildren();
    signatures.clear();
    rows.clear();
    matches = [];
    atEnd = true;
    $("findBar").hidden = true;
    $("find").value = "";
    $("search").value = "";
    warn("");
  }
  state = next;
  online = true;
  attempt = 0;
  document.body.classList.add("online");
  document.body.classList.toggle("working",state.busy);
  $("connection").textContent = "Connected";
  $("title").textContent = state.title;
  $("title").title = state.title;
  $("folder").replaceChildren(icon("folder"),el("span","",state.folder));
  $("folder").title = state.folder;
  $("model").firstElementChild.textContent = state.model || "No model";
  $("model").title = state.modelID || "";
  if (changed("levels",state.levels || [])) {
    $("effort").replaceChildren(...(state.levels || []).map(level => new Option(level,level)));
  }
  $("effort").value = state.effort;
  if (!state.canSwitch) $("models").close();
  if (!state.access) models = [];
  const progress = state.waiting ? "Waiting for your response on the paired device" :
    state.stopping ? "Stopping…" : state.switching ? "Switching…" :
    !state.ready ? "Starting Pi…" : state.busy ? state.status || "Working…" : "";
  $("progress").textContent = progress + (state.queued ? " · "+state.queued+" queued" : "");
  $("progress").hidden = !progress && !state.queued;
  $("hint").textContent = !state.canSend && !progress ? "Check Pi on your device" :
    state.busy ? "Steer now or queue for later" : "Enter to send";
  promptBox.placeholder = state.busy ? "Guide Pi or add a follow-up…" : "Ask Pi…";
  renderChats();
  inspector();
  if (switched) resize();
  controls();
  renderLog();
}
function renderModels() {
  const query = $("filter").value.toLowerCase().trim();
  $("choices").replaceChildren();
  const groups = new Map();
  for (const model of models) {
    if (!(model.id+" "+model.name).toLowerCase().includes(query)) continue;
    if (!groups.has(model.provider)) groups.set(model.provider,[]);
    groups.get(model.provider).push(model);
  }
  if (!groups.size) $("choices").append(note(models.length ? "No matching models." : "Connect a provider on your device."));
  for (const [name,entries] of groups) {
    $("choices").append(el("h2","",name));
    for (const model of entries) {
      const button = row(model.name,() => {
        $("models").close();
        if (state.modelID !== model.id) action("model",{id:model.id});
      });
      button.title = model.id;
      if (state.modelID === model.id) button.setAttribute("aria-current","true");
      button.append(el("small","",model.id.slice(name.length+1)));
      $("choices").append(button);
    }
  }
}
$("model").onclick = async () => {
  $("filter").value = "";
  models = [];
  $("choices").replaceChildren(note("Loading models…"));
  $("models").showModal();
  try {
    const response = await request("models");
    if (!$("models").open || !state.access) return;
    models = response.models;
    renderModels();
  } catch (e) { $("choices").replaceChildren(note(e.message)); }
};
$("models").querySelector("button").onclick = () => $("models").close();
$("filter").oninput = renderModels;
$("filter").onkeydown = e => {
  if (e.key === "Enter" && !e.isComposing) $("choices").querySelector("button")?.click();
};
$("effort").onchange = async () => {
  await action("effort",{level:$("effort").value});
  $("effort").value = state.effort;
};

let closing = false;
function leave() {
  closing = true;
  source?.close();
  clearTimeout(reconnect);
  drafts.clear();
  promptBox.value = "";
  document.body.replaceChildren();
  location.replace("/");
}
async function request(route, data) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(),12000);
  try {
    const response = await fetch("/api/"+route,data ? {
      method:"POST",headers:{"Content-Type":"application/json","X-PocketPi":"1"},
      body:JSON.stringify(data),signal:controller.signal
    } : {cache:"no-store",signal:controller.signal});
    if (response.status === 401) leave();
    const result = await response.json();
    if (!response.ok || result.error) throw new Error(result.error || "Request failed.");
    return result;
  } catch (error) {
    if (error.name !== "Error") throw new Error("Connection interrupted. Check the chat before retrying.");
    throw error;
  } finally { clearTimeout(timer); }
}
async function action(route,data = {}) {
  if (posting || !state || (!online && route !== "logout")) return false;
  posting = true;
  controls();
  warn("");
  try {
    await request(route,{session:state.session,submission:state.submission,model:state.modelID,busy:String(state.busy),...data});
    return true;
  } catch (e) { warn(e.message); return false; }
  finally { posting = false; controls(); }
}
async function connect() {
  clearTimeout(reconnect);
  source?.close();
  if (closing) return;
  try {
    const next = await request("state");
    if (closing) return;
    render(next);
    source = new EventSource("/api/events");
    source.onmessage = event => { if (event.target === source) render(JSON.parse(event.data)); };
    source.onerror = event => { if (event.target === source) offline(); };
  } catch { offline(); }
}
function offline() {
  if (closing) return;
  source?.close();
  online = false;
  document.body.classList.remove("online");
  $("status").textContent = "Offline";
  $("connection").textContent = "Reconnecting…";
  $("hint").textContent = "Keep PocketPi open on the same Wi-Fi";
  $("progress").hidden = true;
  $("models").close();
  controls();
  clearTimeout(reconnect);
  reconnect = setTimeout(connect,Math.min(15000,1000*2**Math.min(attempt++,4)));
}
$("disconnect").onclick = async () => {
  if (confirm("Disconnect this browser and clear its drafts?") && await action("logout")) leave();
};
$("newChat").onclick = async () => {
  hideFloating();
  if (await action("new")) promptBox.focus();
};
$("stop").onclick = () => action("stop");
promptBox.oninput = resize;
promptBox.onkeydown = e => {
  if (e.key === "Enter" && !e.shiftKey && !e.isComposing) {
    e.preventDefault();
    if (!$("send").disabled) $("composer").requestSubmit();
  }
};
$("composer").onsubmit = async e => {
  e.preventDefault();
  if ($("send").disabled) return;
  const text = promptBox.value, session = state.session;
  if (await action("send",{text,mode:$("mode").value})) {
    if (state.session === session) {
      if (promptBox.value === text) promptBox.value = "";
      resize();
      bottom();
      promptBox.focus();
    } else if (drafts.get(session) === text) drafts.delete(session);
  }
};
const starters = [
  "Explain how this project is structured and where I should start.",
  "Review the current changes for bugs and suggest improvements.",
  "Find the test instructions, run the relevant tests and summarize any failures."
];
document.querySelectorAll(".starters button").forEach((b,i) => b.onclick = () => {
  promptBox.setRangeText(starters[i],promptBox.selectionStart,promptBox.selectionEnd,"end");
  promptBox.focus();
  resize();
});
if (navigator.platform.includes("Mac")) $("hotkey").textContent = "⌘ K";
document.addEventListener("keydown",e => {
  if ($("models").open || e.isComposing) return;
  const mod = e.metaKey || e.ctrlKey, key = e.key.toLowerCase();
  if (mod && key === "k") { e.preventDefault(); showChats(); $("search").select(); }
  else if (mod && key === "f") { e.preventDefault(); hideFloating(); showFind(true); }
  else if (e.altKey && key === "n" && !$("newChat").disabled) { e.preventDefault(); $("newChat").click(); }
  else if (key === "escape") {
    if (!$("shade").hidden) hideFloating();
    else if (!$("findBar").hidden) showFind(false);
    else promptBox.focus();
  }
});
window.addEventListener("pagehide",() => { closing = true; source?.close(); clearTimeout(reconnect); });
window.addEventListener("pageshow",event => { if (event.persisted) { closing = false; connect(); } });
connect();
