#!/bin/sh
set -eu
ios_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
python3 "$ios_root/scripts/verify-privacy.py"
python3 -m unittest discover -s "$ios_root/scripts/tests" -p test_privacy.py
