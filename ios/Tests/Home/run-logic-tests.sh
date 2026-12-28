#!/bin/sh
# 在 macOS 上直接编译并运行首页纯逻辑测试，不需要 Xcode 工程或模拟器。
# 用法：ios/Tests/Home/run-logic-tests.sh [CaptureKind.swift 所在路径]
set -eu
ios=$(cd "$(dirname "$0")/../.." && pwd)
kind=${1:-$ios/Storage/CaptureKind.swift}
out=$(mktemp -d /tmp/fubiao-home-test.XXXXXX)
dev=$(xcrun --sdk macosx --show-sdk-platform-path)/Developer
bundle=$out/FubiaoHomeTests.xctest/Contents/MacOS
mkdir -p "$bundle"
cd "$ios"
xcrun --sdk macosx swiftc -emit-library -emit-module -module-name Fubiao -enable-testing -parse-as-library \
    -swift-version 5 -target arm64-apple-macos14 -Xlinker -install_name -Xlinker "$out/libFubiao.dylib" \
    -o "$out/libFubiao.dylib" -emit-module-path "$out/Fubiao.swiftmodule" \
    Core/InboxStore.swift Core/CaptureMedia.swift Core/PairingSync.swift Core/VoiceTodo.swift App/WidgetRequest.swift App/NotificationRequest.swift "$kind" Features/Home/HomeText.swift Features/Home/HomeDates.swift Features/Home/HomeList.swift \
    Features/Home/SeaCollapse.swift Features/Home/HomeModel.swift Features/Pages/TimeSky.swift Design/BuoyPhysics.swift Design/SeaGeometry.swift \
    Features/Sync/SyncModel.swift Features/Sync/SyncText.swift Features/Capture/VoiceRecorder.swift Features/Capture/AttachmentFiles.swift Features/Capture/PhotoLocation.swift \
    Core/Records.swift Features/Home/HomeRecords.swift Features/Pages/Reading.swift Features/Pages/ReadingPosition.swift Features/Pages/EditDraft.swift Features/Pages/DeletedDrafts.swift Features/Ask/AskLogic.swift Features/Ask/TalkLogic.swift Features/Ask/TalkSession.swift Features/Ask/CurationLogic.swift Features/Ask/CurationSession.swift Features/Share/ShareLogic.swift Core/Assistant.swift
xcrun --sdk macosx swiftc -emit-library -module-name FubiaoHomeTests -parse-as-library -swift-version 5 \
    -target arm64-apple-macos14 -I "$out" -L "$out" -lFubiao -I "$dev/usr/lib" -L "$dev/usr/lib" \
    -F "$dev/Library/Frameworks" -Xlinker -rpath -Xlinker "$dev/Library/Frameworks" \
    -Xlinker -rpath -Xlinker "$dev/usr/lib" -Xlinker -bundle -o "$bundle/FubiaoHomeTests" Tests/Home/*.swift
xcrun xctest "$out/FubiaoHomeTests.xctest"
