"""Builds e5-small-v2.tar.gz byte for byte.

    python3 tool/model/build_archive.py DIR OUT

DIR holds LICENSE, model.onnx and model.onnx.data from tool/model/split.py,
and tokenizer.e5tk. The archive is a USTAR tar with every time 0, owner 0
and mode 0644, gzip level 9 with no name and time 0.
"""
import gzip, hashlib, sys, tarfile
from pathlib import Path

FILES = ['LICENSE', 'model.onnx', 'model.onnx.data', 'tokenizer.e5tk']

src, out = Path(sys.argv[1]), Path(sys.argv[2])
with open(out, 'wb') as raw, gzip.GzipFile(filename='', mode='wb', compresslevel=9, fileobj=raw, mtime=0) as gz:
    with tarfile.open(fileobj=gz, mode='w', format=tarfile.USTAR_FORMAT) as tar:
        for name in FILES:
            info = tarfile.TarInfo(name)
            info.size = (src / name).stat().st_size
            info.mode, info.mtime, info.uid, info.gid, info.uname, info.gname = 0o644, 0, 0, 0, '', ''
            with open(src / name, 'rb') as f:
                tar.addfile(info, f)
print(out.name, out.stat().st_size, hashlib.sha256(out.read_bytes()).hexdigest())
