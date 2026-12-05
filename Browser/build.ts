import { EDIT_ACTION_TARGET_HELPERS, HIT_TARGET_HELPERS } from "../work/ego-lite/package/ego-browser/src/driver/action-target.ts";
import { mkdir, writeFile } from "node:fs/promises";

const result = await Bun.build({entrypoints:["Browser/page.ts"],target:"browser",minify:false});
if (!result.success) throw new AggregateError(result.logs,"WebKit browser adapter build failed");
const page = await result.outputs[0].text();
const edit = `(()=>{${EDIT_ACTION_TARGET_HELPERS};return {composedChildren,isActionTargetDisabled,isFillableActionTarget};})()`;
const hit = `(()=>{${HIT_TARGET_HELPERS};return {isInteractiveElement,accessibleName,interceptingElementAtPoint};})()`;
await mkdir("work/resources",{recursive:true});
await writeFile("work/resources/PocketBrowser.js", `(()=>{const egoEdit=${edit};const egoHit=${hit};\n${page}\n})();`);
