# DroidSync Documentation

Welcome to the official technical documentation for **DroidSync**, the high-performance native macOS Android device manager engineered in SwiftUI and Swift 6 by **Kyaw Moe Oo**.

This documentation suite serves as the source of truth for software architecture, feature specifications, engineering protocols, and developer workflows. It is optimized for both human contributors and AI agents working on the codebase.

---

## 📚 Documentation Index

| Guide | Description | Target Audience |
| :--- | :--- | :--- |
| **[System Architecture](ARCHITECTURE.md)** | Technical blueprint, data flow diagrams, Swift 6 concurrency model, ADB subprocess piping, and component hierarchy. | Engineers, Tech Leads, AI Agents |
| **[Feature Catalog & Specs](FEATURES.md)** | Comprehensive specifications of all 10 core features, UX behaviors, keyboard shortcuts, and underlying ADB commands. | Designers, Product Owners, Developers |
| **[Developer Handbook](DEVELOPMENT.md)** | Local environment setup, build workflows, bundle/DMG packaging, testing standards, and troubleshooting. | Contributors, Maintainers |
| **[AI Agent Constitution](../AGENTS.md)** | Mandatory development rules, 100% root cause protocols, approval workflows, and quality standards for AI assistants. | AI Agents, Pair Programmers |

---

## 🧭 System Overview

DroidSync bridges macOS and Android devices using high-throughput Unix subprocess pipes communicating directly with the Android Debug Bridge (`adb`). It operates completely client-side with zero third-party cloud dependencies, offering a native Apple HIG experience.

```mermaid
flowchart TD
    subgraph UI ["SwiftUI & AppKit UI Layer"]
        MainView["MainView (NavigationSplitView)"]
        Sidebar["SidebarView (Navigation)"]
        Sections["Dashboard | FileBrowser | Photos | Apps | StorageLens | WirelessPair"]
        QueueBar["TransferQueueBar"]
    end

    subgraph State ["Reactive State Management (@MainActor)"]
        AppState["AppState (Single Source of Truth)"]
    end

    subgraph Services ["Service & Engine Layer"]
        ADBManager["ADBManager (Process Execution & Streaming)"]
        TransferManager["TransferManager (FIFO Transfer Queue)"]
        PreviewManager["PreviewManager (Quick Look Caching)"]
    end

    subgraph Subprocess ["macOS Subprocess & OS Layer"]
        ADBProc["adb client / daemon"]
        Pipes["Concurrent stdout / stderr Pipes"]
    end

    subgraph Android ["Android Device Layer"]
        Daemon["adbd (Android Device Daemon)"]
        Storage["/sdcard & External SD/OTG"]
        OS["Android OS Services (pm, screencap, etc.)"]
    end

    UI --> State
    State --> Services
    Services --> Subprocess
    Subprocess --> Android
```

---

## 🚀 Quick Navigation for AI Agents

When working on tasks in this repository, follow this reading order:
1. Check **[AGENTS.md](../AGENTS.md)** for communication rules, zero-unapproved-edits directive, and verification standards.
2. Review **[ARCHITECTURE.md](ARCHITECTURE.md)** before designing or modifying services, models, or state flows.
3. Review **[FEATURES.md](FEATURES.md)** to understand the intended user experience and existing feature contracts.
4. Consult **[DEVELOPMENT.md](DEVELOPMENT.md)** for build commands, bundling scripts, and packaging verification.

---

## 📄 Copyright & Licensing

DroidSync is open-source software licensed under the **Apache License, Version 2.0**.

Copyright © 2026 **Kyaw Moe Oo**. All rights reserved.
