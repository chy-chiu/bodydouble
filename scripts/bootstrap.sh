#!/usr/bin/env bash
set -euo pipefail

mkdir -p .build/cache .build/module-cache
SWIFTPM_CACHE_PATH="$PWD/.build/cache" CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" swift test --disable-sandbox
npm --prefix extension test
PYTHONPATH=inference python3 -m unittest discover -s inference/tests -p 'test_*.py'
