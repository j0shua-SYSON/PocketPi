import SwiftUI
import Darwin

/// An Ollama, LM Studio or CLIProxyAPI server found on the local network.
struct LocalServer: Identifiable, Hashable, Sendable {
    let kind: String
    let host: String
    let port: Int
    /// nil when the server only lists its models to a client with one of its API keys.
    let models: Int?
    var id: String { host + ":" + String(port) }
    var baseURL: String { "http://" + host + ":" + String(port) + "/v1" }
}

/// Probes this device's Wi-Fi subnet for model servers, so a private local setup needs no typed address.
enum LocalServerScan {
    /// Every other address on each subnet this device is on (Wi-Fi or a bridge), skipping loopback.
    /// Networks wider than a /24 are searched only in the 254 addresses around this device.
    static func neighbourHosts() -> [String] {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }
        var hosts: [String] = [], seen = Set<String>()
        for entry in sequence(first:first,next:{ $0.pointee.ifa_next }) {
            let flags = Int32(bitPattern:entry.pointee.ifa_flags)
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            let name = String(cString:entry.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            let own = address.withMemoryRebound(to:sockaddr_in.self,capacity:1) { UInt32(bigEndian:$0.pointee.sin_addr.s_addr) }
            var mask: UInt32 = 0xFFFF_FF00
            if let netmask = entry.pointee.ifa_netmask {
                let value = netmask.withMemoryRebound(to:sockaddr_in.self,capacity:1) { UInt32(bigEndian:$0.pointee.sin_addr.s_addr) }
                // A longer prefix is a larger number; never go wider than a /24.
                if value != 0 { mask = max(value,0xFFFF_FF00) }
            }
            let base = own & mask, broadcast = own | ~mask
            guard broadcast > base &+ 1 else { continue }
            for candidate in (base + 1)..<broadcast {
                guard candidate != own else { continue }
                let text = [candidate >> 24,candidate >> 16,candidate >> 8,candidate].map { String($0 & 255) }.joined(separator:".")
                if seen.insert(text).inserted { hosts.append(text) }
            }
        }
        return hosts
    }

    /// The status and JSON object of an unauthenticated GET, or nil if nothing answered.
    private static func get(_ host:String,port:Int,path:String,session:URLSession) async -> (status:Int,json:[String:Any]?)? {
        guard let url = URL(string:"http://" + host + ":" + String(port) + path) else { return nil }
        var request = URLRequest(url:url,timeoutInterval:1.2)
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        guard let (data,response) = try? await session.data(for:request), let http = response as? HTTPURLResponse else { return nil }
        return (http.statusCode,try? JSONSerialization.jsonObject(with:data) as? [String:Any])
    }

    private static func probe(_ host:String,kind:String,port:Int,path:String,key:String,session:URLSession) async -> LocalServer? {
        guard let reply = await get(host,port:port,path:path,session:session), reply.status == 200,
              let list = reply.json?[key] as? [Any] else { return nil }
        return LocalServer(kind:kind,host:host,port:port,models:list.count)
    }

    /// CLIProxyAPI answers GET / without a key with {"message":"CLI Proxy API Server",…}; its model list usually needs one.
    private static func proxy(_ host:String,session:URLSession) async -> LocalServer? {
        let port = 8317
        guard let root = await get(host,port:port,path:"/",session:session), root.status == 200,
              root.json?["message"] as? String == "CLI Proxy API Server" else { return nil }
        let list = await get(host,port:port,path:"/v1/models",session:session)
        let models = list.flatMap { $0.status == 200 ? ($0.json?["data"] as? [Any])?.count : nil }
        return LocalServer(kind:"CLIProxyAPI",host:host,port:port,models:models)
    }

    private static func probe(_ host:String,session:URLSession) async -> [LocalServer] {
        async let ollama = probe(host,kind:"Ollama",port:11434,path:"/api/tags",key:"models",session:session)
        async let studio = probe(host,kind:"LM Studio",port:1234,path:"/v1/models",key:"data",session:session)
        async let cliProxy = proxy(host,session:session)
        return [await ollama,await studio,await cliProxy].compactMap { $0 }
    }

    static func scan() async -> [LocalServer] {
        let hosts = neighbourHosts()
        guard !hosts.isEmpty else { return [] }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.2
        config.timeoutIntervalForResource = 2
        config.waitsForConnectivity = false
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel() }
        var found: [LocalServer] = []
        await withTaskGroup(of:[LocalServer].self) { group in
            var pending = hosts.makeIterator()
            for _ in 0..<64 { if let host = pending.next() { group.addTask { await probe(host,session:session) } } }
            for await result in group {
                found += result
                if Task.isCancelled { group.cancelAll(); break }
                if let host = pending.next() { group.addTask { await probe(host,session:session) } }
            }
        }
        return found.sorted { $0.host.localizedStandardCompare($1.host) == .orderedAscending }
    }
}

/// "Find on Network" for custom endpoints: tap a found server to fill in its address.
struct LocalServerFinder: View {
    let use: (LocalServer) -> Void
    @State private var scanning = false
    @State private var scanned = false
    @State private var found: [LocalServer] = []
    @State private var scan: Task<Void,Never>?
    var body: some View {
        Button {
            scan = Task {
                scanning = true
                let servers = await LocalServerScan.scan()
                // Leaving the screen cancels the search; nothing is left to update then.
                guard !Task.isCancelled else { return }
                found = servers
                scanning = false; scanned = true
                PocketFeedback.announce(found.isEmpty ? String(localized:"No servers found") : String(localized:"Found \(found.count) servers"))
            }
        } label: {
            HStack {
                Label(scanning ? "Searching Your Network…" : "Find on Network",systemImage:"antenna.radiowaves.left.and.right")
                Spacer(minLength:0)
                if scanning { ProgressView() }
            }.frame(minHeight:44).contentShape(Rectangle())
        }
        .disabled(scanning)
        .accessibilityIdentifier("find-local-servers")
        .onDisappear { scan?.cancel(); scan = nil; scanning = false }
        ForEach(found) { server in
            Button { use(server) } label: {
                HStack(spacing:PocketSpacing.control) {
                    Image(systemName:"server.rack").foregroundStyle(.tint).frame(width:28)
                    VStack(alignment:.leading,spacing:2) {
                        Text(verbatim:server.kind).foregroundStyle(Color.primary)
                        Text(verbatim:server.baseURL).font(.caption.monospaced()).foregroundStyle(Color.secondary)
                    }
                    Spacer(minLength:0)
                    Group {
                        if let models = server.models { Text("^[\(models) model](inflect: true)") } else { Text("API key needed") }
                    }.font(.caption).foregroundStyle(Color.secondary)
                }.frame(minHeight:44).contentShape(Rectangle())
            }
            .accessibilityHint("Uses this server’s address")
        }
        if scanned && !scanning && found.isEmpty {
            Text("Nothing answered on the usual ports: Ollama 11434, LM Studio 1234, CLIProxyAPI 8317. Ollama needs OLLAMA_HOST=0.0.0.0 to accept other devices, and LM Studio needs Serve on Local Network turned on. Also allow Local Network for PocketPi in Settings, then search again.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}
