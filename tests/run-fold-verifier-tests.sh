#!/bin/bash
# FoldVerifier／RestoreVerifier 读数改成回调后的单测（性能计划 1B、1C）：延后到来的读数与同步读数判定一致、过期不出结果。
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/fold-verifier-tests
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete -module-cache-path "$(pwd)/.build/module-cache" \
  prototype/Core/FoldVerifier.swift prototype/Effects/RestoreVerifier.swift tests/FoldVerifierTests.swift -o .build/fold-verifier-tests/fold-verifier
.build/fold-verifier-tests/fold-verifier
