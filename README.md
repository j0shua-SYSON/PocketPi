# PocketPi

PocketPi runs the Pi coding agent on iPhone and iPad. It saves files and chat history and runs shell commands on your device. Pi sends prompts, attachments and tool results to the model provider you choose. You can also connect to your own model server.

## Get started

1. Open a successful [GitHub Actions build](https://github.com/j0shua-SYSON/PocketPi/actions/workflows/build.yml) and download the unsigned IPA artifact while signed in to GitHub. Sign and sideload it on a device running iOS or iPadOS 17 or later.
2. Tap **Connect a Provider** in the empty chat (or the model button beside the message field), then **Add Provider**. Choose a service and sign in or enter its API key. Follow the provider’s instructions in the system sign-in window. For Ollama, LM Studio or a compatible endpoint, enter the server address and model IDs.
3. Pick a model and ask Pi to work. Try “Create a hello.txt file in this folder.” Find the result in **Files → On My iPhone/iPad → PocketPi**.

If Files stops working after re-signing, run `python3 Scripts/check_signing.py PocketPi-signed.ipa` on macOS or `py Scripts/check_signing.py PocketPi-signed.ipa` on Windows to check the app and extension identities against their embedded profiles offline. The main app and share extension need the same App Group, `group.com.j0shua.PocketPi`, for sharing into a draft.
macOS also inspects the executable’s signed App ID, and Windows can do the same with `--ldid path/to/ldid.exe` if you already have a local copy. [Apple’s App ID troubleshooting guide](https://developer.apple.com/library/archive/qa/qa1879/_index.html)

## Everyday use

If **Open** stalls in Files, copy the folder in the Files app. In PocketPi, open **Folders**, tap **+**, then **Paste a Copied Folder** under Other Locations. Pi edits that separate copy. **Browse Files App…** mounts the original folder for shared edits.

| To… | Open… |
| --- | --- |
| Switch chats | On iPhone, tap the menu button at the top left of the chat, or swipe from the left edge, to slide out your chats. Pinned chats stay at the top; the folder name at the top switches working folders. On iPad, chats are in the sidebar. **⌘K** (or **Go To…** in the chat menu) searches chats, folders, models, commands and actions. |
| Work on an existing directory | **Folders → +**. Open a PocketPi workspace folder and tap **Use This Folder**, or choose **Browse Files App…** for another location. Pi works directly in the selected folder. |
| Change models | Tap the model beside the message field, then choose a provider. Recent choices and provider defaults appear first, followed by featured releases. **More Models** opens the rest of Pi’s catalog. Your choice is remembered across launches. |
| Attach a photo or file | Tap **+** in the composer. **Attach File** lists your working folder and offers **Browse Files App…** for other locations. **Sketch** lets you draw with Apple Pencil or a finger, and **Attach and Build in Canvas** asks Pi to turn the drawing into a page. Choose a model that supports photos. |
| Talk instead of typing | Tap the microphone in an empty composer and speak; your words appear in the draft. Recognition stays on the device when your language supports it. Tap the speaker under a reply to hear it read aloud. |
| Start a project | **Folders → New Project…** creates a web page, Python, Node or notes project in PocketPi Files, with an `AGENTS.md` that tells Pi what it is, and opens it as the working folder. |
| Review what Pi changed | When a task edits files, tap **files changed** at the end of the chat to see each file’s line-by-line diff. Revert one file or all of them. Files you changed afterwards are kept. |
| Use a model on your network | **Manage Providers → Add Provider → Custom endpoints**. **Find on Network** looks for Ollama, LM Studio and CLIProxyAPI on your Wi-Fi and fills in the address. |
| Edit a file | **Folders → Browse Files**, then tap a text or code file to edit it with syntax colouring, Find and Replace and line numbers. **Ask Pi About This** sends the selection, with its path and lines, to a new message. |
| Use Git | **Folders → Source Control** installs Git in the Linux workstation if needed, then shows changes and diffs, stages, commits, switches branches, pushes and pulls, and clones repositories into new projects. **Ask Pi to Commit** drafts the request for Pi. |
| Keep API keys out of files | **Folders → Secrets** (or **Settings → Secrets**) stores environment variables in the device Keychain for this folder or all projects. Pi, its commands and terminals see them; they never enter the workspace, chats or backups. A `GITHUB_TOKEN` secret signs Git in to HTTPS remotes. |
| Set up a project | Add `.pocketpi/setup.sh` to install what a project needs (Pi does this when it installs tools). **Folders → Run Setup Script** shows it and runs it with live output, for example after a restore or on another device. |
| Preview a server | Servers started in the workstation (by Pi or in Terminal) appear as **localhost:PORT** at the end of the chat and in the browser's page menu; tap one to open it. Pi checks them with its browser tool. |
| Continue on a computer | Choose **Continue on a Computer…** from a chat's menu. The .zip holds the chat, a copy of its project folder (without dependencies or Git data) and the commands to pick it up with `pi --fork` in Pi on a computer. **Settings → Pi Setup on Other Computers** exports or imports skills, prompt templates, extensions and settings, never keys or sign-ins. |
| Undo back to a message | Touch and hold one of your messages and choose **Rewind to Here…**. Pi's file changes since then are undone and the chat continues from that message in a new branch. |
| See what Pi costs | **Settings → Usage** shows estimated cost and tokens by day, model, project and provider. |
| Compare models on one task | In a Git repository, choose **+ → Try in Parallel…**, pick two or three models and start. Each works on its own copy of the project from your last commit, at the same time. Compare their answers, line counts and diffs, then **Use This Attempt** to bring the chosen changes into your working tree for review; the others are removed. |
| Use the iPhone from a laptop | **Settings → Pocket Server**, then **Open to My Network**. Scan the QR code from a laptop or tablet on the same Wi-Fi (or open the address and enter the pairing code) to chat with Pi in a browser, live. Install and turn on **SSH Server**, add your computer's public key, and run the `ssh -p 2222 root@…` command shown. Servers started in the workstation on 0.0.0.0 get a link and QR code for other devices. Off by default, Wi-Fi only, and it works while PocketPi is running. |
| Work overnight | Open **Night Shift** from the chat menu (or **⌘K**), queue tasks for the working folder, and turn on **Run at Night While Charging**. Each task runs in a new chat and, in a clean Git repository, on its own `night/…` branch that's committed afterwards. In the morning, Results show what Pi did, the files it changed and the branch to review. PocketPi must stay running (on the charger, or with background activity allowed), and Pi needs Full Access. |
| Let Pi use your iPhone | Ask Pi about your calendar, reminders, contacts, recent photos or location, to add events and reminders, to remind you later with a notification, or to run one of your Shortcuts and use its result. iOS asks for each kind of data the first time; **Settings → Permissions → iPhone Data and Shortcuts** sets whether Pi may, asks first or never does. |
| Export a chat | Touch and hold a chat, or open the chat menu, and choose **Export as Markdown…** for a readable copy or **Export Session File…** for Pi’s raw session. |
| Search the web | Configure a search service in **Settings → Web Search**, then ask Pi to search or choose **+ → Search the Web** to add a link to your draft. |
| Use a browser | Open **Browser → Pi’s Page** to see and interact with the page Pi controls. **My Page** and **Private Page** are for your own browsing. |
| Run a shell command | Open **Terminal** for an interactive Linux shell in the current workspace. Esc, Tab, Ctrl, arrows and shell punctuation sit above the keyboard. Switching tabs keeps the shell and its scrollback. |
| Use a skill or command | Choose **+ → Skills and Commands** to see what Pi has loaded. |
| Install Pi packages | Open the chat menu **→ Packages**. Search the gallery, review a package and tap **Install**. Pi loads its resources on-device. Open **Installed** to remove it. |

Open **Settings** from the chat menu or sidebar to adjust message queues, context summaries, retries, images and web search. **Settings → Permissions** sets how much Pi may do without asking: **Full Access** (the default) lets Pi run commands, change files and use its browser page freely; **Ask First** asks before each one; **Read Only** blocks them. You can also set shell commands, file changes and browser actions separately. PocketPi records every file Pi changes either way, so you can review and revert them. **Manage Providers** lets you edit or remove connections and import a Pi `models.json` file. Imports keep older models available.

In sideloaded builds, **Settings → Background Activity → Background Location** defaults to **During Tasks**. Choose **Always, Including Idle** to keep requesting updates between tasks or **Off** to stop them. PocketPi discards the coordinates. Leaving location on uses battery, and the system can still suspend or terminate PocketPi. On iOS and iPadOS 26, active Pi tasks also request system-managed background time. Builds generated with `POCKETPI_DISTRIBUTION=store` use that system mechanism and omit background location.

To bring content into a chat, choose **PocketPi** from another app’s Share menu. PocketPi adds the shared text, image or file to a draft when you next open it.

## Your workstation

- **Canvas** previews interactive HTML, CSS and JavaScript from the active folder’s `.pocketpi/canvas/index.html`. Ask Pi to build a dashboard or form. It reloads in place when its files change, and on iPad it can sit beside the chat (**Show Canvas** in the chat toolbar). Pi can look at the rendered page, including its console and errors, to check its own work. Tap **Select an Element…** to point at part of the page and describe a change, or **Ask Pi to Fix It** when the page shows an error. The canvas works offline with built-in Chart.js and marked, the app’s colours as CSS variables, saved page state and live reads of files in the working folder. Inspect its source and console, export a PDF or image, or open it from Shortcuts with **Open Canvas**.
- **Settings → Memory and Persona** lets you edit shared memory and `SOUL.md`. Pi uses the enabled files when you send a message. Project memory follows Pi’s project trust setting. [Bundled pi-memory extension](https://github.com/josephkern/pi-memory/tree/312627ffc5a47de690b3066276009e7d651f8729)
- **Settings → Device Bridge** controls Pi’s native iOS device and file tool. Choose read-only or read/write access to PocketPi Files and folders you’ve connected.
- **Settings → Backup and Restore** can save workstation snapshots to a folder you choose in iCloud Drive. Select a snapshot on another device to restore projects, chats, drafts, memory and configuration. A manual full-system `.tar.gz` also restores installed Linux software. Select connected folders to include their files as local copies. Reconnect other external folders and sign in to your providers on the destination. Project files and Linux home directories can contain secrets.
- **Settings → Setup Guide** reopens the welcome screen, provider sign-in and customization.

## Build and source

Terminal uses SwiftTerm’s native iOS view and an ios-linuxkit pseudo-terminal. PocketPi keeps one shell for each working folder. Switching tabs preserves your shell, command history and scrollback. [SwiftTerm 1.99.5](https://github.com/migueldeicaza/SwiftTerm/tree/ec2cb009ad72ff56ef7046c5977278ea674f4f85)

GitHub Actions builds the unsigned IPA and runs iPhone and iPad simulator tests. An owner who has determined the app’s encryption classification can set the repository variable `POCKETPI_EXPORT_CLASSIFICATION` to `exempt` or `non-exempt` to include it in the built app. Local dependencies and build products go in the ignored `work/` directory. [Build workflow](https://github.com/j0shua-SYSON/PocketPi/actions/workflows/build.yml) · [Build scripts](Scripts)

PocketPi uses the upstream [Pi agent](https://github.com/earendil-works/pi/tree/867444aa64f64a5dd69efe74a620530fa5fd37ea), [ios-linuxkit interpreter](https://github.com/rcarmo/ios-linuxkit/tree/d23ae89c0c3302e175879d20bbcc4136ff16021d), [Alpine Linux](https://alpinelinux.org/) and [Bun](https://github.com/oven-sh/bun/tree/bun-v1.4.4). Its WebKit integration uses page-inspection helpers from [ego-lite](https://github.com/citrolabs/ego-lite/tree/1d6c2e61c99f445f97c5ab1e91b47ee86f207ff9). PocketPi is licensed under [GPL-3.0](LICENSE). Upstream components retain their licenses.
