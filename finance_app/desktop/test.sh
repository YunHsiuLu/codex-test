#!/bin/zsh
set -eu
cd -- "${0:A:h}"
mkdir -p .build/module-cache
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$PWD/.build/module-cache" \
  Sources/Market.swift Sources/Store.swift Tests/Tests.swift -o .build/FinanceDeskTests
.build/FinanceDeskTests
