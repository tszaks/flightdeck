#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/tmp dist/proof
export TMPDIR="$PWD/.build/tmp" SWIFT_MODULECACHE_PATH="$PWD/.build/modules"
PYTHONPATH="$PWD/Sources" python3 -B -m unittest discover -s Tests
cp Settings.md .build/Settings.md
swiftc -swift-version 5 -O -target "$(uname -m)-apple-macosx26.0" Sources/{Search,Finn,MessageAudio,Model,Panel,PanelMotion,Results,Settings,Commands,Answer,MessageActions,MessageStyle,MessageDates,MessageEffects,Utilities,Remote,ToolView,Desk,Tray,TrayShelf,Permissions,Discovery,Brand,Attachments,Tabs,Playback,Spot,Input,NameIndex,FileSuggestions,FilePicker}.swift Tests/*.swift -o .build/tests
.build/tests
