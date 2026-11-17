#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
"$project_root/scripts/check-source.sh"
if [ "$(uname -s)" != Darwin ]; then
    echo 'iOS native tests and app compilation require macOS with Xcode 26+.' >&2
    exit 1
fi
"$project_root/scripts/test.sh"
"$project_root/scripts/build.sh" simulator
