#!/bin/sh
# Builds Ball Hop for the iOS Simulator and, with --run, installs and opens it on the booted one.
set -e
cd "$(dirname "$0")"
out=build/BallHop.app
mkdir -p "$out"
cp Info.plist "$out/"
xcrun -sdk iphonesimulator swiftc -parse-as-library -O -target "$(uname -m)-apple-ios17.0-simulator" \
    BallHop.swift App.swift -o "$out/BallHop"
echo "built $out"
if [ "$1" = "--run" ]; then
    xcrun simctl install booted "$out"
    xcrun simctl launch booted local.ballhop
fi
