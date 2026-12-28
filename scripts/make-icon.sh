#!/bin/sh
# Redraws Resources/AppIcon.icns from the same code that draws the face in the app.
set -eu
cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cat > "$WORK/main.swift" <<'SWIFT'
import AppKit
import SwiftUI
MainActor.assumeIsolated {
    for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
        let renderer = ImageRenderer(content: IconArt().frame(width: 512, height: 512))
        renderer.scale = CGFloat(points * scale) / 512
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        let data = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(using: .png, properties: [:])!
        try! data.write(to: URL(filePath: CommandLine.arguments[1]).appending(path: name))
    }
}
SWIFT
mkdir "$WORK/AppIcon.iconset"
swiftc -swift-version 6 -target arm64-apple-macos26.0 Sources/Assistant/UI/Face.swift Sources/Assistant/UI/FaceAnimator.swift Sources/Assistant/UI/Starlight.swift "$WORK/main.swift" -o "$WORK/icon"
"$WORK/icon" "$WORK/AppIcon.iconset"
iconutil -c icns "$WORK/AppIcon.iconset" -o Resources/AppIcon.icns
echo "Updated Resources/AppIcon.icns"
