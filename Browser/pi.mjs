import {browserCommand,description,schema} from "./commands.mjs";
export default function(pi) {
  pi.registerTool({name:"browser",label:"Browser",description,parameters:schema,
    async execute(_id,args,signal) { return {content:await browserCommand(args,signal),details:{action:args.action}}; }
  });
}
