// Installed exclusively in the simulator test agent directory.
export default function sessionConfirmation(pi) {
  let armed = false;
  pi.registerCommand("confirm-next-chat", {
    description: "Ask before replacing the current test conversation",
    handler: async () => { armed = true; }
  });
  pi.registerCommand("stop-test-worker", {
    description: "Exit the simulator worker to exercise recovery",
    handler: async () => { process.exit(23); }
  });
  pi.on("session_before_switch", async (event, ctx) => {
    if (!armed || event.reason !== "new") return;
    const confirmed = await ctx.ui.confirm("Start the test conversation?", "Keep editing or start a new conversation.");
    if (confirmed) armed = false;
    return { cancel: !confirmed };
  });
}
