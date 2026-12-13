# PocketPi

**A coding agent and a real Linux workstation, on your iPhone and iPad.**

PocketPi puts [Pi](https://github.com/earendil-works/pi), the open-source coding agent, on your device alongside a full Alpine Linux environment, a terminal, Git and your files. Connect the model you prefer, describe what you want built, and watch Pi write, run and test the code in front of you.

Your files, chats and workstation stay on your device. Pi sends prompts, attachments and tool results only to the model provider you choose.

## Features

**An agent that does the work**
- Pi reads your project, edits files, runs commands and checks its own results.
- Works with Anthropic, OpenAI, Google, OpenRouter and other providers, or a model server on your own network such as Ollama or LM Studio.
- Skills, prompt templates and packages extend what Pi can do.

**A complete workstation**
- An Alpine Linux shell with a native terminal and package manager, and a shell for each project that keeps its history as you move around the app.
- Git with diffs, branches and commits, plus GitHub pull requests: open them, follow checks and reviews, merge, and have Pi fix failing checks.
- Servers you start open in the built-in browser, and Pi can test them itself.
- Live Canvas: Pi builds interactive dashboards, charts and forms that update as it works, beside the chat on iPad.

**Your work, with a safety net**
- Open any folder from the Files app, or start a new project from a template.
- Pi's file changes are recorded for each task: review them line by line and revert a file or the whole task.
- Rewind a conversation to an earlier message and take it in a new direction.

**Beyond the chat**
- **Night Shift** works through a queue of tasks overnight while your device charges and PocketPi stays open, each on its own Git branch in a Git project, ready to review in the morning.
- **Parallel Pi** gives the same task to two or three models at once, each on its own copy of a Git project, so you can keep the best result.
- **Pocket Server** lets a laptop or tablet on your Wi-Fi chat with Pi in a browser or connect over SSH.
- **MCP server** lets AI tools on your computer, such as Claude Code and Cursor, use your device’s calendar, reminders, contacts, photos, location, notifications and files, and hand tasks to Pi.
- Pi can use your calendar, reminders, contacts, photos, location, notifications and Shortcuts when you ask it to.

**You stay in control**
- Choose how much Pi may do on its own, from full access to asking before every command or file change.
- Provider sign-ins and API keys stay in the app's protected storage and the device Keychain, never in your projects, chats or backups. Tokens for your own tools go in **Secrets**, kept in the Keychain.
- A Face ID lock, a daily spending limit, and a breakdown of estimated cost by model, project and provider.

## Requirements

An iPhone or iPad running iOS or iPadOS 17 or later. For chat, connect a provider or your own model server, or download a model on a supported device.

## Installation

PocketPi is distributed as an app package for direct installation.

1. Download the latest build of PocketPi from the [project's build page](https://github.com/j0shua-SYSON/PocketPi/actions/workflows/build.yml) (open the most recent successful build and, signed in to GitHub, download **PocketPi-unsigned**).
2. The download contains an unsigned `.ipa`. Sign it with an Apple signing certificate and a provisioning profile that allows it to run on your device, then install it.

## Getting started

1. Tap **Get Started** and choose **Connect a Provider** or **On-Device Models**. You can also restore a backup or explore the workspace first.
2. Review **Permissions**, then open PocketPi and choose a model. You can return to the guide in **Settings → Setup Guide**.
3. Ask Pi for something, such as "Create a small web page that shows today's weather," and follow along as it works. Results are saved in **Files → On My iPhone (or iPad) → PocketPi**.

## Guide

### Chats
Swipe from the left edge on iPhone or open the sidebar on iPad. Pin the chats you use most. Search finds words inside chats as well as titles. Press **⌘K** on a keyboard (or choose **Go To…**) to jump to any chat, folder, model, snippet or action.

Tap **+** beside the message field to attach a photo, file, scanned document or sketch, to search the web (once a search service is set up), or to insert a saved **Snippet**. Tap the microphone in an empty message field to dictate, and the speaker under a reply to hear it read aloud. Touch and hold one of your messages and choose **Rewind to Here…** to undo Pi's file changes since then and continue from that point.

### Projects and files
Open **Folders** to choose where Pi works: a folder in PocketPi, any folder from the Files app, or a **New Project** from a template. In **Browse Files**, tap a text or code file to edit it with syntax highlighting and find and replace. When a task changes files, tap **files changed** at the end of the chat to review each diff and revert what you don't want.

Store API keys and tokens for your own tools in **Secrets**, for one folder or every project. Pi, its commands and the terminal can use them; they never appear in your files, chats or backups.

### Run a model on your device
Open **Models → On-Device Models**. Pick a model, review its license and download one size. Start with 4-bit. Models with **Pi tools** can work on your project. **Text only** models can explain code and suggest edits. Tap an installed model to use it, or the trash button to remove it.

The list estimates what fits your device. Keep PocketPi open while downloading or generating. Long chats may need a smaller model. Downloads stay on this device and are excluded from backups.

### Git and GitHub
**Source Control** shows changes and diffs, stages and commits, switches branches, pushes, pulls and clones. Add a `GITHUB_TOKEN` in **Secrets** to push to GitHub and to work with **Pull Requests**: open one from the current branch, see its checks and reviews, merge it, or ask Pi to fix what's failing.

### Terminal, browser and Canvas
**Terminal** is a full Linux shell in your project, with Esc, Tab, Ctrl and arrow keys above the keyboard. **Browser** shows the page Pi is working with, and has pages of its own for your browsing. Servers you or Pi start appear in the chat; tap one to open it. **Canvas** displays interactive pages Pi builds, side by side with the chat on iPad, and can be exported as a PDF or image.

In Browser or Canvas, open the **…** menu and choose **Point at a Bug**. Tap the problem, mark it with a finger or Apple Pencil and add a note. Review the screenshot or leave it out. **Add to Chat** appends the report to your draft for you to send.

### Compare models
In a Git project, choose **+ → Try in Parallel**. Pick two or three models to work from the last commit. Compare time, tokens and estimated costs side by side. Tap a changed file to see each model’s edits against the same commit.

Select a preset or enter a command and tap **Run Checks** to test each completed attempt in a fresh Git worktree. Include any setup the project needs. Each check gets four minutes. Only run code you trust because it runs in your Linux workstation. **Use This Attempt** stages the chosen changes for review.

### Automation
Open **Night Shift** to queue tasks for tonight, optionally repeating every night or week. Pocket Server also supports SSH and MCP while PocketPi is running.

### Desktop workspace
On a trusted Wi-Fi network, open **Settings → Pocket Server**, turn on **Open to My Network** and enter the address and pairing code in a browser. The connection uses plain HTTP. Keep PocketPi running.

Follow replies, expand tool calls, search messages, steer Pi or queue a follow-up. The inspector shows recent activity and context usage. Turn on **Workspace Controls** on your device to switch chats in the current folder, start a new chat, insert changed file paths and select a model. Changes affect the chat on your device too.

The web view shows up to 80 recent entries and 200 chats. Drafts stay in the tab until you reload or disconnect. **New Code** disconnects all browsers and resets Workspace Controls.

### Settings
- **Permissions:** Full Access, Ask First or Read Only, or set commands, file changes, browser actions and iPhone data individually. Commands you trust can be allowed permanently from the approval card.
- **Privacy:** require Face ID, Touch ID or your passcode to open PocketPi.
- **Usage:** cost and tokens by day, model, project and provider, with an optional daily spending limit.
- **Backup and Restore:** save your workstation to iCloud Drive and restore it on another device.
- **Pi Setup on Other Computers:** carry your skills, prompt templates, extensions and settings to Pi on a Mac or PC (never keys or sign-ins). To pick up a chat there, choose **Continue on a Computer…** in the chat's menu.

## Privacy

PocketPi has no account of its own. Your projects, chats and the Linux workstation are stored on your device. For hosted models, Pi sends prompts, attachments and tool results to the selected provider. On-device models use Apple MLX for local text generation. They download weights from Hugging Face. Web searches, tools and extensions can still contact external services. Commands Pi runs, such as installing packages, connect to the services they use. Backups go only to the iCloud Drive folder you choose. Pocket Server and the MCP server are off by default, work only on your local Wi-Fi, and require pairing or a token.

iOS keeps an app's saved sign-ins after the app is deleted. To remove everything PocketPi has stored, including provider sign-ins, API keys and secrets, use **Settings → Storage → Erase All PocketPi Data** before deleting the app.

## Help

- **Open does nothing in the Files picker.** Choose **Copy a Folder from Files…** in Folders to work on a copy instead.
- **Files or sharing stopped working after you re-signed the app.** Open **Settings → About PocketPi → Signing Check** to see what needs to change.
- **A task stopped in the background.** Keep PocketPi open on the charger, or allow background activity in **Settings → Background Activity**.

To report a problem or suggest a feature, [open an issue](https://github.com/j0shua-SYSON/PocketPi/issues).

## Acknowledgements

PocketPi is built on [Pi](https://github.com/earendil-works/pi), [ios-linuxkit](https://github.com/rcarmo/ios-linuxkit), [Alpine Linux](https://alpinelinux.org/), [Bun](https://bun.sh), [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), [MLX Swift](https://github.com/ml-explore/mlx-swift), [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm), [Swift Transformers](https://github.com/huggingface/swift-transformers) and [ego-lite](https://github.com/citrolabs/ego-lite).

## License

PocketPi is released under the [GPL-3.0 license](LICENSE). Included components keep their own licenses.
