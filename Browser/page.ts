import {PageRefRegistry} from "../work/ego-lite/package/ego-browser/src/page-ref-registry.ts";
import {parseRef} from "../work/ego-lite/package/ego-browser/src/ref-map.ts";
import {compactSnapshotContent} from "../work/ego-lite/package/ego-browser/src/snapshot-result.ts";

// Injected into a private WKContentWorld. The web page cannot call this API.
const registry = new PageRefRegistry();
const documentId = Array.from(crypto.getRandomValues(new Uint32Array(4)), n => n.toString(16)).join("-");
const ids = new WeakMap<Element, number>();
let nodes = new Map<number, Element>();
let next = 1;
function visible(el: Element) {
  const style = getComputedStyle(el);
  return el.getClientRects().length > 0 && style.visibility === "visible" && style.display !== "none"
    && !el.closest("[hidden],[inert],[aria-hidden=true]");
}
const errors: string[] = [];
function remember(message: string) {
  errors.push(message.slice(0, 300));
  if (errors.length > 8) errors.shift();
}
window.addEventListener("error", event => remember(String(event.message || "Page error")));
window.addEventListener("unhandledrejection", () => remember("Unhandled promise rejection"));
window.addEventListener("pocketpi-console-error", event => {
  const detail = (event as CustomEvent).detail;
  if (typeof detail === "string") remember(detail);
});
function snapshot() {
  const refs = [];
  const live = new Map<number, Element>();
  const stack = document.body ? [document.body] : [];
  let visited = 0;
  while (stack.length && refs.length < 220 && ++visited < 12000) {
    const el = stack.pop();
    if (el.hasAttribute("hidden") || ["SCRIPT","STYLE","NOSCRIPT"].includes(el.tagName)) continue;
    const children = egoEdit.composedChildren(el);
    for (let i=children.length-1;i>=0;i--) stack.push(children[i]);
    if (!egoHit.isInteractiveElement(el) || !visible(el)) continue;
    let id = ids.get(el);
    if (!id) { id = next++; ids.set(el,id); }
    const role = el.getAttribute("role") || el.localName;
    const name = (egoHit.accessibleName(el) || el.labels?.[0]?.innerText || el.innerText || el.placeholder || el.alt || "").trim().slice(0,140);
    refs.push({backendNodeId:id,frameId:"main",frameProvenance:"page",documentId,role,name});
    live.set(id,el);
  }
  registry.replace("tab",refs);
  nodes = live;
  const lines = refs.map(r => `  ${r.role} "${r.name}" [ref=@${r.refId}]`).join("\n");
  return {url:location.href,title:document.title,document:documentId,errors:errors.slice(),
    content:compactSnapshotContent("root\n"+lines),text:(document.body?.innerText||"").slice(0,12000)};
}
async function perform(q) {
  if (q.action === "snapshot") return snapshot();
  if (q.document !== documentId) throw Error("The page changed. Take another snapshot.");
  const ref = parseRef(q.ref);
  const stored = ref && registry.forTarget("tab").get(ref);
  const el = stored && nodes.get(stored.backendNodeId);
  if (!el?.isConnected || !visible(el)) throw Error("The control is no longer visible. Take another snapshot.");
  if (egoEdit.isActionTargetDisabled(el)) throw Error("The control is disabled.");
  const reduced = matchMedia("(prefers-reduced-motion: reduce)").matches;
  el.scrollIntoView({block:"center",inline:"nearest",behavior:reduced ? "instant" : "smooth"});
  const outline = el.animate([{outline:"3px solid Highlight"},{outline:"3px solid Highlight"}],{duration:reduced ? 150 : 650});
  if (!reduced) await new Promise(resolve => setTimeout(resolve, 280));
  if (!el.isConnected || !visible(el)) { outline.cancel(); throw Error("The target moved. Take another snapshot."); }
  if (q.action === "click") {
    const rect = el.getBoundingClientRect();
    if (egoHit.interceptingElementAtPoint(el,{x:rect.x+rect.width/2,y:rect.y+rect.height/2}))
      throw Error("Another element covers this control.");
    el.click();
  } else if (q.action === "fill") {
    if (!egoEdit.isFillableActionTarget(el) || el.readOnly) throw Error("The control cannot be edited.");
    const previous = el.getRootNode().activeElement;
    el.focus({preventScroll:true});
    try {
      if (el.isContentEditable) el.textContent = q.text;
      else {
        const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
        Object.getOwnPropertyDescriptor(proto,"value").set.call(el,q.text);
      }
      el.dispatchEvent(new Event("input",{bubbles:true,composed:true}));
      el.dispatchEvent(new Event("change",{bubbles:true}));
    } finally {
      if (previous !== el) {
        el.blur();
        if (previous instanceof HTMLElement && previous.isConnected && previous !== document.body)
          previous.focus({preventScroll:true});
      }
    }
  } else throw Error("Unknown page operation");
  return {url:location.href,completed:q.action};
}
Object.defineProperty(globalThis,"pocketBrowser",{value:{perform}});
