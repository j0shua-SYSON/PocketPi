import SwiftUI
import CoreImage.CIFilterBuiltins

/// A QR code for a link, black on white so cameras read it in dark mode too.
struct QRCodeView: View {
    let text: String
    var body: some View {
        if let image = Self.image(text) {
            Image(uiImage:image).interpolation(.none).resizable().scaledToFit()
                .padding(PocketSpacing.small).background(Color.white,in:RoundedRectangle(cornerRadius:PocketCorner.control,style:.continuous))
                .accessibilityLabel("QR code")
                .accessibilityValue(text)
        }
    }
    static func image(_ text:String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by:CGAffineTransform(scaleX:10,y:10)),
              let image = CIContext().createCGImage(output,from:output.extent) else { return nil }
        return UIImage(cgImage:image)
    }
}

/// Settings → Pocket Server.
struct PocketServerView: View {
    @Bindable var book: Notebook
    @State private var server = PocketServer.shared
    @State private var ports = GuestPorts.shared
    @State private var addingKey = false
    @State private var keyText = ""
    @State private var qrServer: GuestServer?
    @State private var copied = 0
    @State private var removingKey: String?

    var body: some View {
        List {
            Section {
                Toggle("Open to My Network",isOn:$server.enabled).accessibilityIdentifier("pocket-server")
            } footer: {
                Text("Lets your other devices on the same Wi-Fi use this iPhone’s workstation: chat with Pi from a browser, connect with SSH and open servers Pi starts. It works while PocketPi is running and only on Wi-Fi.")
            }
            if let problem = server.problem { Section { IssueLabel(problem) } }
            if server.enabled, let link = server.pairingLink, let web = server.webAddress {
                webSection(link:link,web:web)
            }
            sshSection
            if server.enabled {
                PocketMCPSection(address:server.address)
                serversSection
            }
        }
        .navigationTitle("Pocket Server").navigationBarTitleDisplayMode(.inline)
        .task { server.attach(book); await server.refreshSSH() }
        .sheet(isPresented:$addingKey) { keySheet }
        .sheet(item:$qrServer) { item in
            if let address = server.address {
                let link = "http://" + address + ":" + String(item.port) + "/"
                NavigationStack {
                    VStack(spacing:16) {
                        QRCodeView(text:link).frame(maxWidth:260)
                        Text(verbatim:link).font(.callout.monospaced()).textSelection(.enabled)
                    }
                    .padding().navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { qrServer = nil } } }
                }
                .presentationDetents([.medium])
            }
        }
        .haptic(.success,trigger:copied)
        .confirmationDialog("Remove this key?",isPresented:Binding(get:{ removingKey != nil },set:{ if !$0 { removingKey = nil } }),titleVisibility:.visible) {
            Button("Remove Key",role:.destructive) {
                if let key = removingKey { Task { await server.saveKeys(server.keys.filter { $0 != key }) } }
            }
        } message: { Text("The computer with this key can no longer sign in with SSH.") }
    }

    private func webSection(link:String,web:String) -> some View {
        Section {
            QRCodeView(text:link).frame(width:200,height:200).frame(maxWidth:.infinity).listRowBackground(Color.clear)
            LabeledContent("Address") { Text(verbatim:web).font(.callout.monospaced()).textSelection(.enabled) }
            LabeledContent("Pairing Code") {
                Text(verbatim:String(server.pairingCode.prefix(4)) + "-" + String(server.pairingCode.suffix(4)))
                    .font(.title3.monospaced().weight(.semibold)).textSelection(.enabled)
            }
            Button("New Code",systemImage:"arrow.clockwise") { server.newPairingCode() }
            Toggle("Workspace Controls",isOn:$server.workspaceAccess)
        } header: { Text("Web Workspace") } footer: {
            Text("Allow paired browsers to see and switch chats in this folder, start chats, view changed file names and change models. Resets when the server stops or you create a new code.")
            Text(server.browsers == 0
                 ? "Scan the QR code with your laptop’s or tablet’s camera, or open the address and enter the code. A new code signs out every browser."
                 : "^[\(server.browsers) browser](inflect: true) connected. A new code signs them out.")
        }
    }

    @ViewBuilder private var sshSection: some View {
        Section {
            switch server.ssh {
            case .unknown:
                DelayedProgress("Checking…",inline:true).foregroundStyle(.secondary)
            case .notInstalled:
                Button("Install SSH Server",systemImage:"arrow.down.circle") { Task { await server.installSSH() } }
            case .installing:
                DelayedProgress("Installing Dropbear…",inline:true).foregroundStyle(.secondary)
            case .stopped, .starting, .running, .failed:
                Toggle("SSH Server",isOn:Binding(get:{ [.running,.starting].contains(server.ssh) },set:{ on in
                    if on { Task { await server.startSSH() } } else { server.stopSSH() }
                })).disabled(!server.enabled)
                if case .failed(let message) = server.ssh { IssueLabel(message) }
                if server.ssh == .running, let address = server.address {
                    let command = "ssh -p " + String(PocketServer.sshPort) + " root@" + address
                    HStack {
                        Text(verbatim:command).font(.callout.monospaced()).textSelection(.enabled)
                        Spacer()
                        CopyButton("Copy",text:command,iconOnly:true)
                    }
                }
            }
            if server.ssh != .notInstalled && server.ssh != .unknown && server.ssh != .installing {
                ForEach(server.keys,id:\.self) { key in
                    VStack(alignment:.leading,spacing:2) {
                        Text(verbatim:String(key.split(separator:" ").first ?? "")).font(.caption.weight(.semibold))
                        Text(verbatim:keySummary(key)).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .swipeActions(edge:.trailing,allowsFullSwipe:false) { Button("Remove",systemImage:"minus.circle") { removingKey = key }.tint(.red) }
                }
                Button("Add Public Key…",systemImage:"key") { keyText = ""; addingKey = true }
            }
        } header: { Text("SSH") } footer: {
            Text("Signs in with your computer’s public key only; passwords are turned off. SSH listens only on this iPhone’s Wi-Fi address and stops when Open to My Network is off. Copy a key with: cat ~/.ssh/id_ed25519.pub")
        }
    }

    private var serversSection: some View {
        Section {
            if ports.servers.isEmpty {
                PlaceholderRow("No servers are running. Ask Pi to start one, or run one in Terminal.")
            }
            ForEach(ports.servers) { item in
                if item.shared, let address = server.address {
                    Button { qrServer = item } label: {
                        LabeledContent { Image(systemName:"qrcode").foregroundStyle(.tint) } label: {
                            Text(verbatim:"http://" + address + ":" + String(item.port)).font(.callout.monospaced()).foregroundStyle(Color.primary)
                        }
                    }
                } else {
                    VStack(alignment:.leading,spacing:2) {
                        Text(verbatim:item.title).font(.callout.monospaced())
                        Text("Only on this iPhone. Start it on 0.0.0.0 (for example --host 0.0.0.0) to open it from other devices.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: { Text("Servers in the Workstation") }
    }

    private func keySummary(_ key:String) -> String {
        let parts = key.split(separator:" ")
        let comment = parts.count > 2 ? parts[2...].joined(separator:" ") : ""
        let body = parts.count > 1 ? String(parts[1].suffix(16)) : ""
        return comment.isEmpty ? "…" + body : comment + " · …" + body
    }

    private var keySheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text:$keyText).font(.caption.monospaced()).frame(minHeight:120)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    PasteButton(payloadType:String.self) { if let text = $0.first { keyText = text.trimmingCharacters(in:.whitespacesAndNewlines) } }
                } footer: {
                    let key = keyText.trimmingCharacters(in:.whitespacesAndNewlines)
                    if !key.isEmpty && !PocketServer.validKey(key) {
                        IssueLabel(String(localized:"That doesn’t look like an SSH public key. It starts with ssh-ed25519, ssh-rsa or ecdsa-sha2."),warning:true)
                    } else { Text("Paste one public key, such as the contents of ~/.ssh/id_ed25519.pub.") }
                }
            }
            .navigationTitle("Add Public Key").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { addingKey = false } }
                ToolbarItem(placement:.confirmationAction) {
                    let key = keyText.trimmingCharacters(in:.whitespacesAndNewlines)
                    Button("Add") {
                        Task { await server.saveKeys(server.keys + [key]); addingKey = false }
                    }.disabled(!PocketServer.validKey(key) || server.keys.contains(key))
                }
            }
        }
    }
}
