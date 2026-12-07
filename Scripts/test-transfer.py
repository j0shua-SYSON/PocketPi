"""Exercise the production libarchive adapter on native files and malformed archives."""
import ctypes
import io
from pathlib import Path
import subprocess
import tarfile
import tempfile

base = Path("work/tmp").resolve()
base.mkdir(parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(dir=base) as folder:
    root = Path(folder)
    # The inner Linux installer is linked to the actual guest in the iOS target.
    stub = root / "stub.c"
    stub.write_text("int pp_import(const char*a,const char*b,char*c,int d){return -1;}\n")
    headers = Path("work/vdso-src/deps/libarchive/libarchive").resolve()
    library = Path("work/host-libarchive/libarchive").resolve()
    command = ["cc", "-std=gnu11", "-Wall", "-Werror", "-shared", "-fPIC", f"-I{headers}",
               "App/TransferArchive.c", str(stub), f"-L{library}", f"-Wl,-rpath,{library}",
               "-larchive", "-o", str(root / "transfer.so")]
    subprocess.run(command, check=True)
    lib = ctypes.CDLL(str(root / "transfer.so"))
    def transfer(fn, a, b):
        msg = ctypes.create_string_buffer(1024)
        result = fn(bytes(a), bytes(b), msg, len(msg))
        return result, msg.value.decode()

    source = root / "source"
    (source / "Documents" / "project").mkdir(parents=True)
    (source / "Documents" / "project" / "hello.js").write_bytes(b"hello\n" * 20000)
    (source / "Documents" / "alias").symlink_to("project/hello.js")
    (source / "empty").mkdir()
    archive = root / "station.tar.gz"
    assert transfer(lib.pp_pack, source, archive) == (0, "")
    restored = root / "restored"
    restored.mkdir()
    assert transfer(lib.pp_unpack, archive, restored) == (0, "")
    assert (restored / "Documents/alias").is_symlink()
    assert (restored / "Documents/alias").read_bytes() == b"hello\n" * 20000
    assert (restored / "empty").is_dir()
    for name in ["../outside", "/absolute", "Documents/../outside"]:
        bad = root / "bad.tar.gz"
        with tarfile.open(bad, "w:gz") as tar:
            record = tarfile.TarInfo(name)
            record.size = 1
            tar.addfile(record, io.BytesIO(b"x"))
        assert transfer(lib.pp_unpack, bad, restored)[0] != 0
    assert not (root / "outside").exists()
print("PASS: native workstation archive round-trip, links, empty directories and rejected unsafe names")
