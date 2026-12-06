# PocketPi

PocketPi runs the Pi coding agent on iPhone and iPad. It saves files and chat history and runs shell commands on your device. Pi sends prompts, attachments and tool results to the model provider you choose. You can also connect to your own model server.

## Get started

1. Download `PocketPi-unsigned.ipa` from [Releases](https://github.com/j0shua-SYSON/PocketPi/releases). Sign and sideload it on a device running iOS or iPadOS 17 or later.
2. Open **Models → Connect a provider → Add provider**. Choose a service and sign in or enter its API key. Sign-in opens in your default browser. Return to PocketPi to finish. For Ollama, LM Studio or a compatible endpoint, enter the server address and model IDs.
3. Pick a model and ask Pi to work. Try “Create a hello.txt file in this folder.” Find the result in **Files → On My iPhone/iPad → PocketPi**.

If Files stops working after re-signing, run `python3 Scripts/check_signing.py PocketPi-signed.ipa` on macOS or `py Scripts/check_signing.py PocketPi-signed.ipa` on Windows to compare the bundle ID with the embedded profile offline.
macOS also inspects the executable’s signed App ID, and Windows can do the same with `--ldid path/to/ldid.exe` if you already have a local copy. [Apple’s App ID troubleshooting guide](https://developer.apple.com/library/archive/qa/qa1879/_index.html)

## Everyday use

If **Open** stalls in Files, copy the folder in the Files app. In PocketPi, choose **Folders → Mount folder → Import a copy → Paste**. Pi edits that separate copy. **Browse in Files** mounts the original folder for shared edits.

| To… | Open… |
| --- | --- |
| Work on an existing directory | **Folders → Mount folder**. Open a PocketPi workspace folder and tap **Use this folder**, or choose **Browse in Files** for another location. Pi works directly in the selected folder. |
| Change models | Tap the model beside the message field, then choose a provider. Recent releases appear first. **More models** opens the rest of Pi’s catalog. Your choice is remembered across launches. |
| Attach a photo or file | Tap **+** in the composer. **File** lists your PocketPi workspace and offers **Browse in Files** for other locations. Photos require a model that accepts images. |
| Search the web | Ask Pi to search, or choose **+ → Web search** to add a link to your draft. |
| Use a browser | Open **Browser**, or ask Pi to open and interact with a page. You share the same tab. |
| Run a shell command | Open **Terminal** for an interactive Linux shell in the current workspace. Esc, Tab, Ctrl, arrows and shell punctuation sit above the keyboard. Switching tabs keeps the shell and its scrollback. |
| Use a skill or command | Choose **+ → Skills and commands** to see what Pi has loaded. |
| Install Pi packages | Open the chat menu **→ Packages**. Search the gallery, review a package and tap **Install**. Pi loads its resources on-device. Open **Installed** to remove it. |

Open **Settings** from the chat menu or sidebar to adjust message queues, context summaries, retries, images and web search. **Manage providers** lets you edit or remove connections and import a Pi `models.json` file. Imports keep older models available.

**Background activity** is optional for sideloaded builds. It uses location updates during an active task and discards the coordinates. iOS may show a location indicator, use more battery or suspend the app. [Apple’s background-mode guidance](https://developer.apple.com/app-store/review/guidelines/#software-requirements)

## Build and source

Terminal uses SwiftTerm’s native iOS view and an ios-linuxkit pseudo-terminal. Each window keeps a shell for each working folder. Switching tabs preserves your shell, command history and scrollback. [SwiftTerm 1.99.5](https://github.com/migueldeicaza/SwiftTerm/tree/ec2cb009ad72ff56ef7046c5977278ea674f4f85)

GitHub Actions builds the unsigned IPA and runs iPhone and iPad simulator tests. Local dependencies and build products go in the ignored `work/` directory. [Build workflow](https://github.com/j0shua-SYSON/PocketPi/actions/workflows/build.yml) · [Build scripts](Scripts)

PocketPi uses the upstream [Pi agent](https://github.com/earendil-works/pi/tree/867444aa64f64a5dd69efe74a620530fa5fd37ea), [ios-linuxkit interpreter](https://github.com/rcarmo/ios-linuxkit/tree/d23ae89c0c3302e175879d20bbcc4136ff16021d), [Alpine Linux](https://alpinelinux.org/) and [Bun](https://github.com/oven-sh/bun/tree/bun-v1.4.4). Its WebKit integration uses page-inspection helpers from [ego-lite](https://github.com/citrolabs/ego-lite/tree/1d6c2e61c99f445f97c5ab1e91b47ee86f207ff9). PocketPi is licensed under [GPL-3.0](LICENSE). Upstream components retain their licenses.
