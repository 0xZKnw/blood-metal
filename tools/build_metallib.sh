#!/bin/sh
# build_metallib.sh — compile a Metal Shading Language source file into a precompiled
# .metallib that can be loaded at runtime with metal.Device.new_library_from_file
# or metal.Device.new_library_from_bytes.
#
# Usage: tools/build_metallib.sh [-h] [-o OUTPUT] [INPUT]
#
#   INPUT               .metal source file (default: examples/precompiled/add.metal)
#   -o OUTPUT           .metallib output (default: examples/precompiled/add.metallib)
#   -h, --help          show this help and exit
#
# Environment:
#   METAL_STD           MSL version passed to `metal -std=` (default: metal3.2)
#   MACOS_MIN_VERSION   passed to `-mmacosx-version-min=` (default: 15.0)
#   DEVELOPER_DIR       Xcode developer directory, if xcrun cannot find `metal`
#
# Default paths are resolved from the repository root (the parent of this
# script's directory), so the defaults work from any working directory.
# Explicit INPUT and OUTPUT paths are relative to the current directory.
#
# Requires the Metal toolchain (Xcode 26+ ships it as a downloadable component):
#   xcodebuild -downloadComponent MetalToolchain
set -eu

usage() {
    cat <<'EOF'
Usage: tools/build_metallib.sh [-h] [-o OUTPUT] [INPUT]

Compile a .metal source file into a precompiled .metallib that Blood's metal
package loads with Device.new_library_from_file or Device.new_library_from_bytes.

Arguments:
  INPUT                .metal source file
                       (default: <repo>/examples/precompiled/add.metal)
  -o OUTPUT            .metallib output path
                       (default: <repo>/examples/precompiled/add.metallib)
  -h, --help           show this help and exit

Environment:
  METAL_STD            MSL version for `metal -std=` (default: metal3.2)
  MACOS_MIN_VERSION    deployment target for `-mmacosx-version-min=`
                       (default: 15.0)
  DEVELOPER_DIR        Xcode developer directory; set automatically to
                       /Applications/Xcode.app/Contents/Developer when xcrun's
                       active developer directory has no Metal tools

Pipeline:
  xcrun -sdk macosx metal -std=$METAL_STD -mmacosx-version-min=$MACOS_MIN_VERSION -c INPUT -o tmp.air
  xcrun -sdk macosx metallib tmp.air -o OUTPUT

Examples:
  tools/build_metallib.sh
  tools/build_metallib.sh -o build/add.metallib kernels/add.metal
  tools/build_metallib.sh -h
EOF
}

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(dirname -- "$script_dir")
default_input="$repo_root/examples/precompiled/add.metal"
default_output="$repo_root/examples/precompiled/add.metallib"

input=
output=
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        -o)
            if [ $# -lt 2 ]; then
                echo "build_metallib.sh: -o requires an argument" >&2
                usage >&2
                exit 2
            fi
            output=$2
            shift 2
            ;;
        -o=*)
            output=${1#-o=}
            shift
            ;;
        --)
            shift
            break
            ;;
        -*)
            echo "build_metallib.sh: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
        *)
            if [ -n "$input" ]; then
                echo "build_metallib.sh: unexpected extra argument: $1" >&2
                usage >&2
                exit 2
            fi
            input=$1
            shift
            ;;
    esac
done
while [ $# -gt 0 ]; do
    if [ -n "$input" ]; then
        echo "build_metallib.sh: unexpected extra argument: $1" >&2
        usage >&2
        exit 2
    fi
    input=$1
    shift
done

[ -n "$input" ] || input=$default_input
[ -n "$output" ] || output=$default_output

if [ -z "$output" ]; then
    echo "build_metallib.sh: -o requires a non-empty path" >&2
    exit 2
fi

if [ ! -f "$input" ]; then
    echo "build_metallib.sh: input not found: $input" >&2
    exit 1
fi

# xcode-select often points at CommandLineTools, which ships no Metal compiler.
# Fall back to an installed Xcode before giving up.
if ! xcrun -sdk macosx --find metal >/dev/null 2>&1 || ! xcrun -sdk macosx --find metallib >/dev/null 2>&1; then
    if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
        DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
        export DEVELOPER_DIR
    fi
fi

if ! xcrun -sdk macosx --find metal >/dev/null 2>&1 || ! xcrun -sdk macosx --find metallib >/dev/null 2>&1; then
    echo "build_metallib.sh: xcrun cannot find the Metal tools (metal, metallib)." >&2
    echo "  Install the Metal toolchain:  xcodebuild -downloadComponent MetalToolchain" >&2
    echo "  Or select Xcode:              sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
    exit 1
fi

out_dir=$(dirname -- "$output")
if [ ! -d "$out_dir" ]; then
    mkdir -p -- "$out_dir" || {
        echo "build_metallib.sh: cannot create output directory: $out_dir" >&2
        exit 1
    }
fi

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/build_metallib.XXXXXX") || exit 1
trap 'rm -rf "$tmp_dir"' EXIT HUP INT TERM
air="$tmp_dir/kernel.air"

metal_std=${METAL_STD:-metal3.2}
min_macos=${MACOS_MIN_VERSION:-15.0}

xcrun -sdk macosx metal -std="$metal_std" -mmacosx-version-min="$min_macos" -c "$input" -o "$air"
xcrun -sdk macosx metallib "$air" -o "$output"

if [ ! -s "$output" ]; then
    echo "build_metallib.sh: metallib did not produce $output" >&2
    exit 1
fi

echo "built $output"
