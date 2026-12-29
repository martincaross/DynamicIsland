# DynamicIsland

**Native macOS Dynamic Island / notch bar utility built with Swift 6 and Swift Package Manager.**

*(Private repository. Build artifacts under `.build/` and compiled `*.app/` bundles are excluded from version control.)*

---

## Preview

![Notch Bar Screenshot](screenshot.png)

---

## Overview

A lightweight native macOS utility designed around the MacBook notch geometry, built directly in Swift 6 without web-view wrappers.

---

## Tech Stack

- **Language:** Swift 6.4 (`ApproachableConcurrency` enabled)
- **Build System:** Swift Package Manager (`Package.swift`)
- **Platform:** macOS native windowing and UI frameworks
- **Testing:** SwiftPM test target (`notch_barTests`)

---

## Architecture & Engineering Trade-offs

- **Native Swift vs Electron / Tauri:** Writing the utility in pure Swift avoids shipping a Chromium runtime for a persistent menu-bar/notch overlay, keeping idle RAM usage low and granting direct access to native macOS display and notch coordinate APIs.
- **SwiftPM Package Structure:** Keeping the project as a clean Swift Package (`Package.swift`, `Sources/`, `Tests/`) rather than a heavy `.xcodeproj` makes builds reproducible from the terminal and easy to version cleanly in Git.
- **Opt-In Swift Concurrency Safety:** Enabling `ApproachableConcurrency` catches thread-safety bugs early across UI and background tasks.

---

## Build & Test

```bash
swift build
swift test
```

For a release build:

```bash
swift build -c release
```
