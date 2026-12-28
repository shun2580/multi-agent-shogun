#!/usr/bin/env bash
# Builds the small root file system tar for the self-test WSL (shogun-shrinktest, see
# compact-wsl.ps1 -SelfTest): sh, dd, mkdir, rm, sha256sum, sync and fstrim of this Ubuntu
# with their libraries, the two test scripts below, and a few fixed text files. No key, setting, host or user name of this machine goes in: the files under /etc
# are written from the text below, and every entry belongs to root with time 0.
# Usage: mkrootfs.sh <output.tar>     Needs no root. Leaves nothing but the output.
set -euo pipefail
out=${1:?usage: mkrootfs.sh <output.tar>}
python3 -I - "$out" <<'PY'
import io, os, re, subprocess, sys, tarfile

out = sys.argv[1]
libdir = "usr/lib/x86_64-linux-gnu"
loader = "usr/lib64/ld-linux-x86-64.so.2"

# name in the tar -> path on this machine (links are followed)
tools = {
    "usr/bin/dash": "/usr/bin/dash",
    "usr/bin/rm": "/usr/bin/rm",
    "usr/sbin/fstrim": "/usr/sbin/fstrim",
    # dd, sync, sha256sum and mkdir are one program that looks at the name it was called by.
    "usr/bin/coreutils": "/usr/bin/dd",
}
links = {"usr/bin/sh": "dash", "usr/bin/dd": "coreutils", "usr/bin/sync": "coreutils",
         "usr/bin/sha256sum": "coreutils", "usr/bin/mkdir": "coreutils"}
# A /usr/bin/dd that is its own program (not the shared one) must not stand in for the others.
real = {os.path.realpath("/usr/bin/" + n) for n in ("dd", "sync", "sha256sum", "mkdir")}
if len({os.stat(p).st_size for p in real}) != 1:
    sys.exit("mkrootfs: dd, sync, sha256sum and mkdir are not one program here; list them one by one")

files = {name: os.path.realpath(src) for name, src in tools.items()}
for src in list(files.values()):
    for line in subprocess.run(["ldd", src], check=True, capture_output=True, text=True).stdout.splitlines():
        if "not found" in line:
            sys.exit("mkrootfs: missing library: " + line)
        m = re.search(r"(/\S+) \(0x", line)
        if not m:
            continue
        p = m.group(1)
        if os.path.basename(p).startswith("ld-linux"):
            files[loader] = os.path.realpath(p)
        else:
            files[libdir + "/" + os.path.basename(p)] = os.path.realpath(p)

texts = {
    # The test scripts refuse to run anywhere without this.
    "etc/shrinktest": "shogun-shrinktest\n",
    "etc/passwd": "root:x:0:0:root:/root:/bin/sh\n",
    "etc/group": "root:x:0:\n",
    # The test distribution must not reach the Windows drives or start Windows programs.
    "etc/wsl.conf": "[automount]\nenabled=false\nmountFsTab=false\n"
                    "[interop]\nenabled=false\nappendWindowsPath=false\n"
                    "[gpu]\nenabled=false\n[general]\nguiApplications=false\n"
                    "[network]\ngenerateHosts=false\ngenerateResolvConf=false\n",
    # No Start menu entry and no terminal profile for it on the Windows side.
    "etc/wsl-distribution.conf": "[shortcut]\nenabled=false\n[windowsterminal]\nenabled=false\n",
}
# The sizes and the number of files come from compact-wsl.ps1 (through the helper).
scripts = {
    "test/fill.sh": r"""#!/bin/sh
# fill.sh <round> <removed KB> <kept KB> <pairs>: writes the two kinds of file in turn, removes the
# first kind and notes the checksum of the others. Round 2 adds the same again.
set -eu
export LC_ALL=C
[ -f /etc/shrinktest ] || exit 1
round=${1:?round}
drop=${2:?removed KB}
keep=${3:?kept KB}
pairs=${4:?pairs}
cd /data
mkdir -p "r$round"
i=0
while [ $i -lt "$pairs" ]; do
  dd if=/dev/urandom of="r$round/d$i" bs="${drop}k" count=1 iflag=fullblock status=none
  dd if=/dev/urandom of="r$round/k$i" bs="${keep}k" count=1 iflag=fullblock status=none
  i=$((i + 1))
done
# Written out first, so that the removed files really take their place on the disk.
sync
rm "r$round"/d*
[ "$round" != 1 ] || : > sums
sha256sum "r$round"/k* >> sums
sync
""",
    "test/verify.sh": r"""#!/bin/sh
# Every kept file must read back as it was written.
set -eu
[ -f /etc/shrinktest ] || exit 1
cd /data
[ -s sums ]
sha256sum -c --quiet sums
""",
}
dirs = ["test", "usr", "usr/bin", "usr/sbin", "usr/lib", libdir, "usr/lib64", "etc", "root", "tmp",
        "proc", "sys", "dev", "run", "mnt", "var", "var/tmp", "data"]
top = {"bin": "usr/bin", "sbin": "usr/sbin", "lib": "usr/lib", "lib64": "usr/lib64"}

def entry(name, kind, mode):
    t = tarfile.TarInfo(name)
    t.type, t.mode, t.mtime, t.uid, t.gid, t.uname, t.gname = kind, mode, 0, 0, 0, "root", "root"
    return t

with tarfile.open(out, "w", format=tarfile.GNU_FORMAT) as tar:
    for d in dirs:
        tar.addfile(entry(d, tarfile.DIRTYPE, 0o1777 if d in ("tmp", "var/tmp") else 0o755))
    for name, target in sorted({**top, **links}.items()):
        t = entry(name, tarfile.SYMTYPE, 0o777)
        t.linkname = target
        tar.addfile(t)
    for name, src in sorted(files.items()):
        with open(src, "rb") as f:
            data = f.read()
        t = entry(name, tarfile.REGTYPE, 0o755)
        t.size = len(data)
        tar.addfile(t, io.BytesIO(data))
    for name, body in sorted(scripts.items()):
        data = body.encode("ascii")
        t = entry(name, tarfile.REGTYPE, 0o755)
        t.size = len(data)
        tar.addfile(t, io.BytesIO(data))
    for name, body in sorted(texts.items()):
        data = body.encode("ascii")
        t = entry(name, tarfile.REGTYPE, 0o644)
        t.size = len(data)
        tar.addfile(t, io.BytesIO(data))
PY
sha256sum "$out"
