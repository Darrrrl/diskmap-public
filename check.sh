#!/bin/sh
# Build and test everything. Must pass at every milestone.
set -eu
cd "$(dirname "$0")"
swift build
swift test
