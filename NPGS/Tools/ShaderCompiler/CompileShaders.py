"""Build only the explicit manifest; validate before installing either runtime mirror."""
import argparse
import array
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import FunctionControls
import ShaderToolchain

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
SOURCE = ROOT / "Sources/Engine/Shaders"
MANIFEST = HERE / "CompileShaders.cfg"
FLAGS = ["-V", "--target-env", "vulkan1.3", "-Od", "--preamble-text",
         "#extension GL_GOOGLE_include_directive : require"]
# SSA temporarily allocates more IDs than remain live; reclaim between optimization stages.
OPTIMIZER_FLAGS = ["--max-id-bound=16777215"]
FINAL_FLAGS = ["--compact-ids", "--ssa-rewrite", "--compact-ids", "-O", "--remove-unused-interface-variables", "--eliminate-dead-variables", "--compact-ids"]
OPTIMIZER_CONFIG = HERE / "OptimizeShaders.cfg"
# Prune composite state first, then inline the terminal transport module.
# Early exhaustive inlining exhausts IDs; leaving it to the driver stalls creation.
LATE_INLINE_FLAGS = ["--inline-entry-points-exhaustive", "--eliminate-dead-functions",
    "--eliminate-dead-code-aggressive", "--compact-ids", "--ssa-rewrite", "--compact-ids",
    "-O", "--remove-unused-interface-variables", "--eliminate-dead-variables", "--compact-ids"]

def enable_inlining(path, selected=None):
    words = array.array("I")
    words.frombytes(path.read_bytes())
    names = {}
    offset = 5
    while offset < len(words):
        count, opcode = words[offset] >> 16, words[offset] & 65535
        if opcode == 5:
            names[words[offset + 1]] = words[offset + 2:offset + count].tobytes().split(b"\0", 1)[0].decode().split("(", 1)[0]
        if opcode == 54 and (selected is None or names.get(words[offset + 2]) in selected):
            words[offset + 3] &= ~2
        offset += count
    path.write_bytes(words.tobytes())



def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def dependencies(path, found=None):
    found = set() if found is None else found
    path = path.resolve()
    if path in found:
        return found
    if not path.is_relative_to(SOURCE.resolve()) or "新黑洞单文件" in path.parts:
        raise ValueError(f"Production dependency outside the live shader tree: {path}")
    found.add(path)
    for name in re.findall(r'^\s*#include\s+"([^"\n]+)"', path.read_text(encoding="utf-8"), re.M):
        dependencies(path.parent / name, found)
    return found


def read_manifest():
    entries = []
    for line in MANIFEST.read_text(encoding="utf-8").splitlines():
        line = line.split("//", 1)[0].strip()
        if not line:
            continue
        source, output, *macros = line.split()
        if Path(output).name != output or not output.endswith(".spv"):
            raise ValueError(f"Invalid output name: {output}")
        entries.append((source, output, macros))
    if len({item[1] for item in entries}) != len(entries):
        raise ValueError("Duplicate output in shader manifest")
    return entries


def tool(name):
    path = shutil.which(name)
    if path:
        return path
    sdk = os.environ.get("VULKAN_SDK")
    if sdk and (Path(sdk) / "Bin" / (name + ".exe")).exists():
        return str(Path(sdk) / "Bin" / (name + ".exe"))
    raise FileNotFoundError(f"{name} is required (Vulkan SDK)")


def install(outputs, destinations, provenance, directory):
    # Every module has already compiled and validated. Keep exact prior bytes for rollback.
    prior = {}
    try:
        for destination in destinations:
            destination.mkdir(parents=True, exist_ok=True)
            for source in outputs:
                target = destination / source.name
                if target.exists() and digest(target) == digest(source):
                    continue
                prior[target] = target.read_bytes() if target.exists() else None
                temporary = target.with_suffix(".spv.pending")
                shutil.copy2(source, temporary)
                temporary.replace(target)
        for destination in destinations:
            for source in outputs:
                if digest(destination / source.name) != digest(source):
                    raise RuntimeError(f"Install hash mismatch: {destination / source.name}")
    except BaseException:
        for target, content in prior.items():
            if content is None:
                target.unlink(missing_ok=True)
            else:
                target.write_bytes(content)
        raise
    record = {"destinations": [str(p) for p in destinations], "modules": provenance}
    (directory / "installed.json").write_text(json.dumps(record, indent=2), encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=HERE / "build")
    parser.add_argument("--install", action="store_true", help="Install into Assets/Shaders")
    parser.add_argument("--destination", type=Path, help="Override the runtime shader folder for --install")
    parser.add_argument("--exclude", action="append", default=[], help="Skip an exact output name")
    parser.add_argument("--reuse-from", type=Path, help="Read validated modules from another build directory")
    parser.add_argument("--only", action="append", help="Output-name substring; may be repeated")
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("--glslang", type=Path,
                        help="Override the pinned glslang executable for an isolated compiler experiment")
    args = parser.parse_args()
    directory = args.output.resolve()
    directory.mkdir(parents=True, exist_ok=True)
    compiler = str(args.glslang.resolve() if args.glslang else ShaderToolchain.compiler())
    validator, optimizer = tool("spirv-val"), tool("spirv-opt")
    compiler_flags = FLAGS
    version = subprocess.check_output([compiler, "--version"], text=True) + subprocess.check_output([optimizer, "--version"], text=True)
    (directory / "toolchain.json").write_text(json.dumps({
        "compiler": compiler, "compiler_sha256": digest(Path(compiler)),
        "compiler_flags": compiler_flags, "optimizer": optimizer,
        "optimizer_sha256": digest(Path(optimizer)), "validator": validator,
        "validator_sha256": digest(Path(validator)), "versions": version,
    }, indent=2), encoding="utf-8")
    metadata_file = directory / "manifest.json"
    old = json.loads(metadata_file.read_text(encoding="utf-8")) if metadata_file.exists() else {}
    reuse = {}
    if args.reuse_from:
        index = args.reuse_from / "manifest.json"
        if index.is_file():
            reuse = json.loads(index.read_text(encoding="utf-8"))
    manifest = read_manifest()
    active_outputs = {entry[1] for entry in manifest}
    old = {name: record for name, record in old.items() if name in active_outputs}
    entries = [e for e in manifest if e[1] not in args.exclude
               and (not args.only or any(name in e[1] for name in args.only))]
    if not entries:
        raise ValueError("No shader matched --only")

    def compile_one(entry):
        source, output, macros = entry
        flags = compiler_flags
        deps = {p.relative_to(SOURCE).as_posix(): digest(p) for p in sorted(dependencies(SOURCE / source))}
        late_inline = output == "WorldScene_finish.frag.spv"
        signature_data = [version, flags, OPTIMIZER_FLAGS, FINAL_FLAGS, digest(OPTIMIZER_CONFIG), digest(Path(FunctionControls.__file__)), macros, deps]
        if late_inline:
            signature_data.append(["terminal-inline-v1", LATE_INLINE_FLAGS, "PlanetEvaluateLocalMaterial"])
        signature = hashlib.sha256(json.dumps(signature_data, sort_keys=True).encode()).hexdigest()
        target = directory / output
        cached = old.get(output, {})
        # Share only identical modules. Revalidate the local copy before installation.
        if cached.get("input_hash") != signature or not target.exists():
            candidate = reuse.get(output, {})
            if candidate.get("input_hash") == signature:
                other = args.reuse_from / output
                if other.is_file() and digest(other) == candidate["sha256"]:
                    shutil.copyfile(other, target)
                    cached = candidate
        if not (target.exists() and cached.get("input_hash") == signature and cached.get("sha256") == digest(target)):
            print(f"Compile {output}", flush=True)
            # 对所有模块使用相同顺序；先清理复合状态，再构造 SSA 并执行完整 -O。
            with tempfile.TemporaryDirectory(prefix="shader-", dir=directory) as temporary:
                raw = Path(temporary) / "raw.spv"
                clean = Path(temporary) / "clean.spv"
                commands = [
                    [compiler, *flags, *("-D" + m for m in macros), str(SOURCE / source), "-o", str(raw)],
                    [optimizer, "--target-env=vulkan1.3", *OPTIMIZER_FLAGS, "-Oconfig=" + str(OPTIMIZER_CONFIG), str(raw), "-o", str(clean)],
                    [optimizer, "--target-env=vulkan1.3", *OPTIMIZER_FLAGS, *FINAL_FLAGS, str(clean), "-o", str(target)],
                ]
                diagnostics = []
                for stage, command in enumerate(commands):
                    result = subprocess.run(command, capture_output=True, text=True)
                    diagnostics.append(result.stdout + result.stderr)
                    (directory / (output + ".log")).write_text("\n".join(diagnostics), encoding="utf-8")
                    if result.returncode:
                        raise RuntimeError(f"{output}: build stage {stage} exit {result.returncode:#x}\n{result.stdout}{result.stderr}")
                    if stage == 0:
                        FunctionControls.apply(raw)
                        if late_inline:
                            enable_inlining(raw, {"PlanetEvaluateLocalMaterial"})
                if late_inline:
                    inline_input = Path(temporary) / "inline.spv"
                    shutil.copy2(target, inline_input)
                    enable_inlining(inline_input)
                    result = subprocess.run([optimizer, "--target-env=vulkan1.3", *OPTIMIZER_FLAGS,
                        *LATE_INLINE_FLAGS, str(inline_input), "-o", str(target)], capture_output=True, text=True)
                    diagnostics.append(result.stdout + result.stderr)
                    (directory / (output + ".log")).write_text("\n".join(diagnostics), encoding="utf-8")
                    if result.returncode:
                        raise RuntimeError(f"{output}: late inline failed\n{result.stdout}{result.stderr}")
        result = subprocess.run([validator, "--target-env", "vulkan1.3", str(target)], capture_output=True, text=True)
        if result.returncode:
            raise RuntimeError(result.stderr)
        return output, {"source": source, "macros": macros, "input_hash": signature,
                        "sha256": digest(target), "dependencies": deps}

    with ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
        # Consume every result before considering installation.
        futures = [pool.submit(compile_one, entry) for entry in entries]
        metadata, errors = {}, []
        for future in futures:
            try:
                name, record = future.result()
                metadata[name] = record
            except Exception as error:
                errors.append(str(error))
    old.update(metadata)
    pending = metadata_file.with_suffix(".pending")
    pending.write_text(json.dumps(old, indent=2), encoding="utf-8")
    pending.replace(metadata_file)
    if errors:
        raise RuntimeError("\n".join(errors))
    if args.install:
        install([directory / name for name in metadata],
                [args.destination or ROOT / "Assets/Shaders"], metadata, directory)
    print(f"Validated {len(metadata)} modules" + ("; installed" if args.install else ""))


if __name__ == "__main__":
    main()

