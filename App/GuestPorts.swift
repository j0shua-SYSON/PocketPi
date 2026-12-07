import SwiftUI
import Darwin

/// A server listening inside the Linux guest, such as `npm run dev` or `python3 -m http.server`.
struct GuestServer: Identifiable, Hashable, Sendable {
    let port: Int
    /// The loopback address the server answers on: IPv4 when it listens there, otherwise IPv6.
    let host: String
    /// Listening on every address (0.0.0.0 or ::), so other devices on the Wi-Fi can reach it through Pocket Server.
    var shared = false
    var id: Int { port }
    var url: URL { URL(string:"http://" + host + ":" + String(port) + "/")! }
    var title: String { "localhost:" + String(port) }
}

/// The guest runs inside this app's process, so its sockets are the app's own. A TCP socket that is
/// listening here is a server something in the guest started, reachable from the browser at localhost.
@MainActor @Observable final class GuestPorts {
    static let shared = GuestPorts()
    private(set) var servers: [GuestServer] = []
    @ObservationIgnored private var loop: Task<Void,Never>?

    /// Checks every two seconds while the app is in the foreground.
    func start() {
        guard loop == nil else { return }
        loop = Task {
            while !Task.isCancelled {
                let found = await Task.detached(priority:.utility) { GuestPorts.listening() }.value
                if Task.isCancelled { return }
                if found != servers { servers = found }
                try? await Task.sleep(for:.seconds(2))
            }
        }
    }
    func stop() {
        loop?.cancel(); loop = nil
    }

    /// Every listening TCP socket in this process, by port.
    /// Pocket Server's own web page and SSH ports aren't pages to open.
    nonisolated static let reserved: Set<Int> = [8765,2222]
    nonisolated static func listening() -> [GuestServer] {
        var v4 = Set<Int>(), v6 = Set<Int>(), everywhere = Set<Int>()
        let limit = min(Int(getdtablesize()),16384)
        for fd in Int32(0)..<Int32(limit) {
            var info = stat()
            guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFSOCK else { continue }
            var value: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd,SOL_SOCKET,SO_TYPE,&value,&length) == 0, value == SOCK_STREAM else { continue }
            var address = sockaddr_storage()
            var size = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let named = withUnsafeMutablePointer(to:&address) { pointer in
                pointer.withMemoryRebound(to:sockaddr.self,capacity:1) { getsockname(fd,$0,&size) }
            }
            guard named == 0 else { continue }
            let family = Int32(address.ss_family)
            let port: UInt16
            switch family {
            case AF_INET:
                let (number,any) = withUnsafePointer(to:address) {
                    $0.withMemoryRebound(to:sockaddr_in.self,capacity:1) { (UInt16(bigEndian:$0.pointee.sin_port),$0.pointee.sin_addr.s_addr == 0) }
                }
                port = number
                if any { everywhere.insert(Int(number)) }
            case AF_INET6:
                let (number,any) = withUnsafePointer(to:address) {
                    $0.withMemoryRebound(to:sockaddr_in6.self,capacity:1) { pointer in
                        (UInt16(bigEndian:pointer.pointee.sin6_port),withUnsafeBytes(of:pointer.pointee.sin6_addr) { $0.allSatisfy { $0 == 0 } })
                    }
                }
                port = number
                if any { everywhere.insert(Int(number)) }
            default:
                continue
            }
            guard port != 0 else { continue }
            // Listening sockets report SO_ACCEPTCONN; where that isn't available, a bound stream socket with no peer is one.
            value = 0; length = socklen_t(MemoryLayout<Int32>.size)
            if getsockopt(fd,SOL_SOCKET,SO_ACCEPTCONN,&value,&length) == 0 {
                guard value != 0 else { continue }
            } else {
                var peer = sockaddr_storage()
                var peerSize = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let connected = withUnsafeMutablePointer(to:&peer) { pointer in
                    pointer.withMemoryRebound(to:sockaddr.self,capacity:1) { getpeername(fd,$0,&peerSize) }
                }
                guard connected != 0, errno == ENOTCONN else { continue }
            }
            if family == AF_INET { v4.insert(Int(port)) } else { v6.insert(Int(port)) }
        }
        return v4.union(v6).subtracting(reserved).sorted().map {
            GuestServer(port:$0,host:v4.contains($0) ? "127.0.0.1" : "[::1]",shared:everywhere.contains($0))
        }
    }
}

/// Capsules for running servers; tapping one opens it in the Browser tab.
struct GuestServerStrip: View {
    let servers: [GuestServer]
    let open: (GuestServer) -> Void
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing:PocketSpacing.small) {
                ForEach(servers) { server in
                    Button { open(server) } label: {
                        Label { Text(verbatim:server.title) } icon: { Image(systemName:"network") }
                            .font(.subheadline.weight(.medium)).padding(.horizontal,PocketSpacing.control).frame(minHeight:36)
                            .background(PocketFill.inset,in:Capsule()).frame(minHeight:44).contentShape(Capsule())
                    }
                    .buttonStyle(.plain).foregroundStyle(Color.primary)
                    .accessibilityLabel(String(localized:"Server on port \(String(server.port))"))
                    .accessibilityHint("Opens it in the Browser tab")
                    .accessibilityIdentifier("guest-server-" + String(server.port))
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}
