#!/bin/zsh
# Runs unit tests. With only Command Line Tools installed (no Xcode), swift-testing
# lives outside the default search paths, so point the compiler/linker at it.
set -e
cd "$(dirname "$0")/.."
FW=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
LIB=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
if [[ -d $FW/Testing.framework ]] && ! xcode-select -p | grep -q Xcode.app; then
  exec swift test -Xswiftc -F$FW -Xlinker -F$FW -Xlinker -rpath -Xlinker $FW -Xlinker -rpath -Xlinker $LIB "$@"
fi
exec swift test "$@"
