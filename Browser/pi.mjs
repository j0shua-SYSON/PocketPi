import {browserCommand,description,schema,searchCommand,searchDescription,searchSchema} from "./commands.mjs";
export default function(pi) {
  pi.registerTool({name:"browser",label:"Browser",description,parameters:schema,
    async execute(_id,args,signal) { return {content:await browserCommand(args,signal),details:{action:args.action}}; }
  });
  pi.registerTool({name:"web_search",label:"Web search",description:searchDescription,parameters:searchSchema,
    async execute(_id,args,signal) { return {content:await searchCommand(args,signal),details:{query:args.query}}; }
  });
}
