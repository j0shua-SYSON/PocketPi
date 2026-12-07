import Darwin
import Foundation

enum PipeReader {
    /// One owner reads this descriptor. GCD schedules work only when bytes or EOF are ready.
    static func drain(_ file:FileHandle,on queue:DispatchQueue,receive:@escaping (Data)->Void,finished:@escaping ()->Void) {
        let source = DispatchSource.makeReadSource(fileDescriptor:file.fileDescriptor,queue:queue)
        var buffer = [UInt8](repeating:0,count:32*1024)
        source.setEventHandler {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(file.fileDescriptor,$0.baseAddress,$0.count) }
            if count > 0 { receive(Data(buffer.prefix(count))) }
            else if count == 0 || (errno != EINTR && errno != EAGAIN) { source.cancel() }
        }
        source.setCancelHandler {
            try? file.close()
            finished()
        }
        source.resume()
    }
}
