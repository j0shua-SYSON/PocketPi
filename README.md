# PocketPi

PocketPi runs the upstream Pi coding agent on iPhone and iPad. Its SwiftUI client talks to Pi’s JSONL RPC interface over pipes. Pi owns the agent loop, tools, provider catalog, sessions, skills, extensions, compaction and steering. Bun and Pi run inside the app’s ARM64 Linux guest. The Apple Foundation Models integration is a Pi provider extension.

## Use

Open **Models** to select Apple Foundation Models or enter an API key for a Pi provider. Foundation Models requires an eligible iOS or iPadOS 26 device with Apple Intelligence enabled and its system model downloaded. API models send prompts and tool results to the selected service. The agent, files and session history live on the device. Pi starts with its offline flag to suppress startup downloads.

The workspace appears in **Files → On My iPhone/iPad → PocketPi**. Pi’s read, write, edit and shell tools work in that folder. Choose **Shell command** in the conversation toolbar to run a command through Pi. Sending a message during a turn steers the agent, and Stop sends Pi’s abort command. The iPad sidebar lists saved Pi sessions. The compact layout exposes the same list through navigation.

To use an OpenAI-compatible server or another custom provider, choose **Models → Import models.json** and select your Pi configuration in Files. Imports replace the local model configuration. Credentials stay in Pi’s private agent directory, separate from the workspace exposed in Files.

## Build

The **Build PocketPi** GitHub Actions workflow produces an unsigned device IPA for signing and a simulator test run. Local project checkouts, tool installations, generated Xcode projects, caches, build products and downloaded artifacts belong in the ignored paths. The Windows development host needs Git and an authenticated GitHub CLI.

The workflow builds the guest VDSO on Linux, checks out Pi at the revision in `Scripts/pins.sh`, and installs the full coding-agent release using the installer lock from that checkout. The pinned ios-linuxkit packager verifies the Alpine, Bun and runtime-library checksums. macOS runners build the kernel and interpreter for device and simulator, link the SwiftUI app and package its filesystem.

The default runtime uses ios-linuxkit’s interpreter with runtime code generation disabled. An unvalidated AOT image can crash even when the interpreter covers untranslated instructions. An accelerated build requires matching guest binaries, an observed target-device layout, linked translations, and device qualification.

## Upstream source

- [Pi 1.0.2](https://github.com/earendil-works/pi/tree/cd32f7725fdbddbaecdff5b1e68491563394e0ca) supplies the agent, tools, provider implementations and RPC protocol.
- [ios-linuxkit](https://github.com/rcarmo/ios-linuxkit/tree/d23ae89c0c3302e175879d20bbcc4136ff16021d) supplies the Linux kernel emulation, Asbestos interpreter and filesystem importer. Its GPL license and iOS additional terms apply.
- [Alpine Linux](https://alpinelinux.org/) supplies the ARM64 userland. [Bun](https://github.com/oven-sh/bun/tree/bun-v1.4.4) runs Pi inside the guest.

PocketPi’s iOS integration is distributed under GPL-3.0. Upstream components retain their own licenses and attributions.
