#!/bin/zsh
# Builds iedt in the project folder. Needs the Xcode command line tools (xcode-select --install).
set -e
cd "${0:A:h}"
swiftc -O -swift-version 5 -module-name iedt *.swift -o ../iedt
echo "Built ${PWD:h}/iedt"
