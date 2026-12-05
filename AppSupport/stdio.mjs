import { writeSync } from "node:fs";
import { Writable } from "node:stream";

// Bun's asynchronous pipe writer can return EINVAL inside ios-linuxkit.
// Keep Pi's JSONL protocol and send its bytes through the guest write syscall.
for (const [fd, stream] of [[1, process.stdout], [2, process.stderr]]) {
  const sink = new Writable({
    write(bytes, _encoding, done) {
      let offset = 0;
      function flush() {
        try {
          while (offset < bytes.length) {
            const count = writeSync(fd, bytes, offset, Math.min(16384, bytes.length - offset), null);
            if (!count) throw Error("Pipe closed during write");
            offset += count;
          }
          done();
        } catch (error) {
          if (error.code === "EAGAIN" || error.code === "EINTR") setTimeout(flush, 2);
          else done(error);
        }
      }
      flush();
    }
  });
  sink.on("error", error => stream.emit("error", error));
  stream.write = sink.write.bind(sink);
}
