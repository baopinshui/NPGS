"""Pinned upstream compiler with the glslang local-array layout fix."""
from pathlib import Path
import hashlib
import io
import urllib.request
import zipfile

VERSION = "16.6.0"
URL = ("https://github.com/KhronosGroup/glslang/releases/download/" + VERSION
       + "/glslang-" + VERSION + "-windows-x86_64-release.zip")
ARCHIVE_SHA256 = "82bf434e69b9bb4829de7e2b4bc2c5e7a7861e53d66cf75e5cc70f5f694a8d9b"
EXECUTABLE_SHA256 = "9643709c02c83e26773f96b6a87f197ab2e84f78be0879ad8fb3619418b5d9ad"


def compiler():
    destination = Path(__file__).resolve().parent / "toolchain" / ("glslang-" + VERSION) / "glslang.exe"
    if destination.exists():
        if hashlib.sha256(destination.read_bytes()).hexdigest() != EXECUTABLE_SHA256:
            raise RuntimeError("Shader compiler hash mismatch: " + str(destination))
        return destination
    print("Downloading pinned Khronos glslang " + VERSION, flush=True)
    with urllib.request.urlopen(URL, timeout=60) as response:
        archive = response.read()
    if hashlib.sha256(archive).hexdigest() != ARCHIVE_SHA256:
        raise RuntimeError("Shader compiler archive hash mismatch")
    with zipfile.ZipFile(io.BytesIO(archive)) as files:
        executable = files.read("bin/glslang.exe")
    if hashlib.sha256(executable).hexdigest() != EXECUTABLE_SHA256:
        raise RuntimeError("Shader compiler executable hash mismatch")
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_bytes(executable)
    return destination


if __name__ == "__main__":
    print(compiler())
