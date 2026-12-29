#!/bin/sh
# Runs the logic checks (parsing, bands, freshness, URL). Needs only swiftc.
set -e
cd "$(dirname "$0")"
swiftc -swift-version 5 Sources/Logic.swift Tests/main.swift -o /tmp/haloaqimenu-check
/tmp/haloaqimenu-check
