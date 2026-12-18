#!/bin/bash
# Regenerates Sources/HardwareKitAndroid/Generated from android.jar with swift-java's wrap-java.
# Usage: SWIFT_JAVA=<swift-java checkout> ANDROID=<PureSwift/Android checkout> JAVA_HOME=<jdk> Scripts/generate-android-usb-wrappers.sh
# Afterwards drop the UsbDeviceConnection.requestWait methods (UsbRequest is not wrapped) and wrap each file in `#if os(Android)`.
set -euo pipefail
: "${SWIFT_JAVA:?}" "${ANDROID:?}"
A="$ANDROID/Sources"; J="$SWIFT_JAVA/Sources"
"$SWIFT_JAVA/.build/release/swift-java" wrap-java --swift-module HardwareKitAndroid \
  --config Sources/HardwareKitAndroid/swift-java.config --cp "$ANDROID/jar/android.jar" \
  -o Sources/HardwareKitAndroid/Generated \
  --depends-on SwiftJava="$J/SwiftJava/swift-java.config" \
  --depends-on AndroidContent="$A/AndroidContent/swift-java.config" \
  --depends-on AndroidOS="$A/AndroidOS/swift-java.config" \
  --depends-on AndroidApp="$A/AndroidApp/swift-java.config" \
  --depends-on JavaUtil="$J/JavaStdlib/JavaUtil/swift-java.config"
