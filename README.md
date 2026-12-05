# PocketPi

PocketPi runs the upstream Pi coding agent on iPhone and iPad. Its SwiftUI client talks to Pi’s JSONL RPC interface over pipes. Pi owns the agent loop, tools, provider catalog, sessions, skills, extensions, compaction and steering. Bun and Pi run inside the app’s ARM64 Linux guest.

## Use

On first launch, open **Models → Connect a provider → Add provider**. Pick a Pi API-key provider and enter the fields it requests. PocketPi starts Pi and shows the models it reports. API models send prompts, attachments and tool results to the selected service. The agent, files and session history live on the device. Pi starts with its offline flag to suppress startup downloads.

The workspace appears in **Files → On My iPhone/iPad → PocketPi**. Pi’s read, write, edit and shell tools work in that folder. The guest includes `rg` and `fd` for offline searches. Choose **Shell command** in the conversation toolbar to run a command through Pi. Sending a message during a turn steers the agent, and Stop sends Pi’s abort command. On iPad, the sidebar keeps saved sessions, the browser and folders beside the conversation. Narrow windows use compact navigation.

For an OpenAI-compatible server, Ollama or LM Studio, add an endpoint under **Custom endpoints**. Enter the base URL and model IDs, and mark any models that accept photos. **Manage providers** lets you edit or remove a connection. Imports merge providers and models by ID. Open a provider to see its current picks, then **More models** for the rest. New imports, Pi’s provider default and the active selection guide the short list. Search covers the entire catalog. PocketPi remembers your explicit selection across launches and asks for a new choice if it becomes unavailable.

Open **Settings** from the conversation menu or sidebar to change how Pi handles steering, follow-up messages, skills, context compaction, retries and images. Saving applies those choices to Pi’s settings file and reloads the agent. Project-specific Pi settings can override global defaults.

**Settings → Background activity** offers an optional location-based mode for sideloaded builds. During a Pi turn or shell command it requests low-accuracy location updates and discards the coordinates. iOS can show the location indicator, use additional battery, or interrupt work. Without permission the app uses the background time iOS grants. Apple reserves background modes for their intended purpose in App Review guideline 2.5.4. [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/#software-requirements)

Code, shell output and tool results open on tap. Expanded output supports selection, scrolling and copying. The image picker prepares a JPEG on device for vision-capable models and displays the attachment in the conversation while Pi processes it.

### Folders and browser

The composer’s **+** menu attaches a workspace file, adds a photo for a model that accepts images, or inserts a skill or command reported by Pi. In a wide iPad window, models and commands open beside their composer controls. Compact windows use sheets. The model picker shows thinking effort when the selected model offers multiple levels. PocketPi resizes photos on device before passing them to Pi.

Use the sidebar’s magnifier or Command-F to find a conversation. Long-press a session to pin it, or long-press the active session to rename it in Pi’s history. Command-N opens a new chat.

In **Folders**, choose **Mount folder** and select a directory in Files. Pi switches its working directory to that folder and opens its session there. Its file and shell tools operate on the selected files in place. Bookmarks restore folder access on the next launch. Select another working folder before swiping to unmount a directory.

**Browser** opens a persistent native WebKit tab. You and Pi use the same page and website data. Ask Pi to open an HTTP or HTTPS address, inspect a page, fill a field, click a control or take a screenshot. The browser tool returns a document ID and element references with each snapshot. Navigation invalidates references to the previous page. Page content returned to a model goes to the provider selected in Pi.

The in-guest command `pocketpi-browser-mcp` also exposes the shared tab to local MCP clients over standard input and output. Its `browser` tool supports `open`, `snapshot`, `click`, `fill`, `back`, `forward` and `screenshot`. Pi registers the same operations directly. Both clients communicate with the native tab through the app’s private directory.

Pi and MCP also expose `web_search`. It sends a query through the native networking stack and returns titles, URLs and snippets while the browser keeps its current page. You can also choose **+ → Web search** and tap a result to add its link to your draft. Under **Settings → Web search**, choose the keyless Wiby independent-web index, Brave Search with your API key, a JSON-enabled SearXNG instance, or Off. [Wiby](https://wiby.me/about/) · [Brave Search API](https://api-dashboard.search.brave.com/documentation/services/web-search) · [SearXNG Search API](https://docs.searxng.org/dev/search_api.html)

## Build

The **Build PocketPi** GitHub Actions workflow produces an unsigned device IPA for signing and a simulator test run. Local project checkouts, tool installations, generated Xcode projects, caches, build products and downloaded artifacts belong in the ignored paths. The Windows development host needs Git and an authenticated GitHub CLI.

The workflow builds the guest VDSO on Linux, checks out Pi at the revision in `Scripts/pins.sh`, and installs the full coding-agent release using the installer lock from that checkout. The pinned ios-linuxkit packager verifies the Alpine, Bun and runtime-library checksums. macOS runners build the kernel and interpreter for device and simulator, link the SwiftUI app and package its filesystem.

The default runtime uses ios-linuxkit’s interpreter with runtime code generation disabled. An unvalidated AOT image can crash even when the interpreter covers untranslated instructions. An accelerated build requires matching guest binaries, an observed target-device layout, linked translations, and device qualification.

## Upstream source

- [Pi 1.0.2](https://github.com/earendil-works/pi/tree/cd32f7725fdbddbaecdff5b1e68491563394e0ca) supplies the agent, tools, provider implementations and RPC protocol.
- [ego-lite](https://github.com/citrolabs/ego-lite/tree/1d6c2e61c99f445f97c5ab1e91b47ee86f207ff9) supplies the MIT-licensed page-reference registry, snapshot compaction, composed-tree traversal, editing and hit-testing helpers compiled into PocketPi’s isolated WebKit content world. The public project distributes its desktop browser separately. PocketPi supplies the native browser interface, WebKit integration and MCP server.
- [ios-linuxkit](https://github.com/rcarmo/ios-linuxkit/tree/d23ae89c0c3302e175879d20bbcc4136ff16021d) supplies the Linux kernel emulation, Asbestos interpreter and filesystem importer. Its GPL license and iOS additional terms apply.
- [Alpine Linux](https://alpinelinux.org/) supplies the ARM64 userland. [Bun](https://github.com/oven-sh/bun/tree/bun-v1.4.4) runs Pi inside the guest.

PocketPi’s iOS integration is distributed under GPL-3.0. Upstream components retain their own licenses and attributions.
