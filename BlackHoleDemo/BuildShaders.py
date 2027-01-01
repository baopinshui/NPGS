"""Compile and validate the two standalone shader variants for BlackHoleDemo."""
from pathlib import Path
import argparse
import re
import shutil
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve().parent
PROJECT = HERE.parent / "NPGS"
SHADERS = PROJECT / "Sources/Engine/Shaders"
COMPILER = PROJECT / "Tools/ShaderCompiler"


def check_layout(shader, method):
    # Compare every member, including the extra geodesic optics fields in the separated version.
    fields = (PROJECT / 'Sources/Program/BlackHoleArgsFields.inc').read_text('utf8')
    members = re.findall(r'BLACK_HOLE_ARG\(([^,]+),\s*(\w+)\)', fields)
    if method == 'hamilton':
        extended = {'CameraView', 'CameraProjection', 'CameraRayFrame', 'CameraRadialFrame'}
        members = [(kind, name) for kind, name in members if name not in extended]
    assembly = subprocess.check_output(['spirv-dis', shader]).decode('utf8')
    names = dict(re.findall(r'OpMemberName %BlackHoleArgs (\d+) "(\w+)"', assembly))
    offsets = dict(re.findall(r'OpMemberDecorate %BlackHoleArgs (\d+) Offset (\d+)', assembly))
    if len(names) != len(members):
        raise RuntimeError(f'{shader.name} has a different BlackHoleArgs layout')
    offset = 0
    sizes = {'glm::mat4x4': 64, 'glm::vec4': 16, 'int': 4, 'float': 4}
    for index, (kind, name) in enumerate(members):
        key = str(index)
        if names[key] not in (name, 'i' + name) or int(offsets[key]) != offset:
            raise RuntimeError(f'{shader.name} has a different layout at {name}')
        offset += sizes[kind]


def optimize_separated(shader, work):
    # Keep the order of floating-point operations in the disk noise lattice.
    config = (COMPILER / 'OptimizeShaders.cfg').read_text(encoding='utf-8-sig')
    steps = [line.strip() for line in config.splitlines()
             if line.startswith('--') and line.strip() != '--redundancy-elimination']
    optimizer = ['spirv-opt', '--target-env=vulkan1.2', '--max-id-bound=16777215',
                 '--preserve-interface', '--preserve-bindings']
    intermediate = work / shader.name
    subprocess.run([*optimizer, *steps, shader, '-o', intermediate], check=True)
    subprocess.run([*optimizer, '--compact-ids', '--ssa-rewrite', '--compact-ids',
                    *steps, '--compact-ids', intermediate, '-o', shader], check=True)
    subprocess.run(['spirv-val', '--target-env', 'vulkan1.2', shader], check=True)


def build_shaders(work):
    result = work / 'compiled'
    result.mkdir()
    folder = SHADERS / '新黑洞单文件'

    def compile_fragment(source, name, *options):
        target = result / name
        subprocess.run(['glslc', '--target-env=vulkan1.2', '-fshader-stage=frag',
                        '-I' + str(SHADERS), *options, source, '-o', target], check=True)
        subprocess.run(['spirv-val', '--target-env', 'vulkan1.2', target], check=True)

    for method in ['hamilton', 'separated']:
        for stage in ['prepass', 'composite']:
            name = f'BlackHole_{method}_{stage}.frag.spv'
            compile_fragment(folder / f'BlackHole_{stage}.frag.glsl', name, '-DNPGS_BH_' + method.upper())
            if method == 'separated':
                optimize_separated(result / name, work)
            check_layout(result / name, method)

    compile_fragment(SHADERS / 'ColorBlend.frag.glsl', 'ColorBlend.frag.spv', '-DNPGS_SINGLE_FILE_DEMO')
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=HERE / 'bin/x64/Release/Assets/Shaders')
    parser.add_argument('--shaders-only', action='store_true', help='Rebuild only the five demo modules')
    args = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix='BlackHoleDemo-') as directory:
        shaders = build_shaders(Path(directory))
        if not args.shaders_only:
            # The engine also loads shared UI, lens and world shaders during startup.
            command = [sys.executable, COMPILER / 'CompileShaders.py',
                       '--output', HERE / 'obj/Shaders', '--reuse-from', COMPILER / 'build',
                       '--install', '--destination', args.output]
            for shader in shaders.iterdir():
                command.extend(['--exclude', shader.name])
            subprocess.run(command, check=True)
        shutil.copytree(shaders, args.output, dirs_exist_ok=True)


if __name__ == '__main__':
    main()
