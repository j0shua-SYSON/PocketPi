import { builtinProviders } from "../work/guest/opt/pi/node_modules/@earendil-works/pi-ai/dist/providers/all.js";
import { defaultModelPerProvider } from "../work/guest/opt/pi/node_modules/@earendil-works/pi-coding-agent/dist/core/model-resolver.js";
import { writeFile } from "node:fs/promises";

// Derive the fields and credential keys from the pinned Pi provider's own login
// prompts, including the extra account fields for multi-tenant services.
const presets = [];
for (const provider of builtinProviders()) {
  const login = provider.auth.apiKey?.login;
  // Anthropic directs third-party clients to its API-key flow.
  const oauth = provider.auth.oauth && provider.id !== "anthropic" ? provider.auth.oauth.loginLabel || "Sign in with " + provider.name : undefined;
  const preset = {id:provider.id,name:provider.name,fields:[],defaultModel:defaultModelPerProvider[provider.id],oauth};
  const models = provider.getModels();
  const model = models.find(item => item.id === preset.defaultModel) ?? models[0];
  preset.baseURL = provider.baseUrl ?? model?.baseUrl;
  preset.protocolID = model?.api;
  preset.families = [...new Set(models.map(item => item.name.split(/[ /–:-]/)[0]))].slice(0,24);
  preset.keyPage = ({
    openai:"https://platform.openai.com/api-keys",anthropic:"https://platform.claude.com/settings/keys",
    google:"https://aistudio.google.com/app/apikey",openrouter:"https://openrouter.ai/settings/keys",
    deepseek:"https://platform.deepseek.com/api_keys",groq:"https://console.groq.com/keys",
    mistral:"https://console.mistral.ai/api-keys",xai:"https://console.x.ai"
  })[provider.id];
  if (!login) { if (oauth) presets.push(preset); continue; }
  const prompts = new Map();
  const credential = await login({
    signal: new AbortController().signal,
    notify() {},
    async prompt(prompt) {
      if (prompt.type === "select") {
        const method = prompt.options.find(o => ["api-key", "bearer-token"].includes(o.id));
        if (!method) throw new Error("Unsupported key setup for " + provider.id);
        return method.id;
      }
      if (!["secret","text"].includes(prompt.type)) throw new Error("Unexpected prompt from " + provider.id);
      const marker = "pocketpi-field-" + prompts.size;
      prompts.set(marker, {label:prompt.message.replace(/^Enter /i,""),secret:prompt.type === "secret"});
      return marker;
    }
  });
  const fields = [];
  for (const [key,value] of Object.entries({key:credential.key,...credential.env})) {
    if (!prompts.has(value)) throw new Error("Unsupported credential field for " + provider.id);
    fields.push({key,...prompts.get(value)});
  }
  if (provider.id === "azure-openai-responses") fields.push({key:"AZURE_OPENAI_RESOURCE_NAME",label:"Azure resource name",secret:false});
  if (provider.id === "amazon-bedrock") fields.push({key:"AWS_REGION",label:"AWS region",secret:false});
  if (fields.length || oauth) presets.push({...preset,fields});
}
if (!presets.some(p=>p.id==="google") || !presets.some(p=>p.id==="openai")) throw Error("Incomplete Pi catalog");
await writeFile("work/resources/ProviderPresets.json",JSON.stringify(presets));
console.log("Built native setup forms for " + presets.length + " upstream Pi providers.");
