#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
xcodebuild -project NineRide.xcodeproj -scheme NineRide -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
mkdir -p dist/Payload
cp -R build/Build/Products/Release-iphoneos/NineRide.app dist/Payload/
# Supply a structurally valid ad-hoc signature for re-signing tools. This is not an installation identity.
codesign --force --sign - --timestamp=none dist/Payload/NineRide.app
codesign --verify --deep --strict dist/Payload/NineRide.app
(cd dist && zip -qry NineBotPlay-Pro-0.6.15-CarPlayLayout-OST-resign.ipa Payload)
(cd dist && shasum -a 256 NineBotPlay-Pro-0.6.15-CarPlayLayout-OST-resign.ipa > NineBotPlay-Pro-0.6.15-CarPlayLayout-OST-resign.ipa.sha256)
# Corresponding source and relinkable object files for statically linked LGPL components.
git archive --format=zip -o dist/NineRide-source.zip HEAD
tar -czf dist/NineRide-relink-kit.tar.gz build/Build/Intermediates.noindex/NineRide.build/Release-iphoneos/NineRide.build/Objects-normal vendor/ffmpeg-iphoneos vendor/lyrics-iphoneos
