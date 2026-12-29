#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

cd "$PROJECT_DIR"

echo "Building WhisperBar..."
swift build -c release

echo "Build complete!"
echo "Binary at: $(swift build -c release --show-bin-path)/WhisperBar"
