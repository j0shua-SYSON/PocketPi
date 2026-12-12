"""Supply the separately built AArch64 Linux VDSO to the Apple cross build."""
from pathlib import Path
import subprocess
root = Path("work/runtime")
if not root.exists():
    subprocess.run(["git", "clone", "--quiet", "--local", "work/linuxkit", str(root)], check=True)
def revision(path):
    return subprocess.check_output(["git", "-C", str(path), "rev-parse", "HEAD"]).strip()

if revision(root) != revision("work/linuxkit"):
    raise RuntimeError("work/runtime is based on a different linuxkit revision. Move it aside and rerun.")
subprocess.run(["git", "-C", str(root), "submodule", "update", "--init", "--depth", "1", "deps/libarchive"], check=True)
apply = ["git", "-C", str(root), "apply"]
for name in ["linuxkit-pty-limit.patch", "linuxkit-archive.patch"]:
    patch = str((Path("AppSupport") / name).resolve())
    if subprocess.run([*apply, "--reverse", "--check", patch], capture_output=True).returncode:
        subprocess.run([*apply, patch], check=True)
vdso = Path("work/libvdso.so.elf").resolve()
if vdso.read_bytes()[:4] != b"\x7fELF":
    raise ValueError("Missing guest VDSO")
(root / "vdso/arm64/meson.build").write_text(
    "vdso = custom_target('guest-vdso', input: '" + str(vdso) + "', "
    "output: 'libvdso.so.elf', command: ['cp', '@INPUT@', '@OUTPUT@'])\n"
)
