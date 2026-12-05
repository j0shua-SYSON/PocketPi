// Refresh with a local copy of the models.dev API used by Pi's catalog generator.
// Only Pi's native chat models can enter the picker. No provider keys are needed.
import { readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { pathToFileURL } from "node:url";

const [catalogPath, installPath = "work/guest/opt/pi"] = process.argv.slice(2);
if (!catalogPath) throw Error("Pass a local copy of https://models.dev/api.json");
const db = JSON.parse(await readFile(catalogPath, "utf8"));
const modulePath = path.resolve(installPath, "node_modules/@earendil-works/pi-ai/dist/providers/all.js");
const { builtinProviders } = await import(pathToFileURL(modulePath));
const result = {};
for (const provider of builtinProviders()) {
  const entries = db[provider.id]?.models;
  if (!entries) continue;
  const rows = provider.getModels().flatMap(({ id }) => {
    const model = entries[id];
    if (!model || model.status === "deprecated" || model.tool_call === false ||
        /(?:^|[-/:])(?:healthcare|tts|transcribe|deep-research|robotics)(?:$|[-/:])/.test(id) ||
        !model.modalities?.output?.includes("text") || !/^\d{4}-\d{2}-\d{2}$/.test(model.release_date) ||
        /(?:^|[-:/])latest$/.test(id)) return [];
    return [{ id, date:model.release_date, family:model.family || id }];
  }).sort((a,b) => b.date.localeCompare(a.date) || a.id.length-b.id.length || a.id.localeCompare(b.id));
  // Keep the newest release and a choice of model lines, even for large aggregators.
  const families = new Set();
  const unique = rows.filter(row => {
    if (families.has(row.family)) return false;
    families.add(row.family);
    return true;
  });
  const shortlist = [...new Set([...rows.slice(0,3), ...unique, ...rows])].slice(0,6)
    .sort((a,b) => b.date.localeCompare(a.date) || a.id.length-b.id.length || a.id.localeCompare(b.id));
  if (shortlist.length) result[provider.id] = shortlist.map(({id,date}) => ({id,date}));
}
if (!result.google?.length || !result.openai?.length) throw Error("Incomplete release metadata");
await writeFile("AppSupport/FeaturedModels.json", JSON.stringify(result,null,2) + "\n");
