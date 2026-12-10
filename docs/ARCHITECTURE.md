# NexUtility architecture

One SwiftUI app for iPhone and iPad (iOS/iPadOS 27+), sideloaded through Flarestore. The full feature
spec is the "NexUtility feature spec" doc in the claude.ai project; this file covers how the code is laid out.

## Layout

```
App/                      the app target (shell, settings, capability check). Rarely changes.
  Sources/ToolModules.swift   the list of feature modules (fixed: one line per package, already complete)
  Sources/Shell/          tabs, Home, Tools, Search, History, Inbox, router, deep links
  Sources/Settings/       settings pages
  Sources/Diagnostics/    Capability Check (what survived signing)
Extensions/Widget/        Home Screen widget (favorites via the App Group)
Extensions/Share/         share-sheet extension (files/text into the App Group inbox)
Packages/
  NexCore/      UI-free: job engine, tool metadata + search, record stores, paths, settings keys, entitlements
  NexUI/        SwiftUI shared layer: ToolDescriptor/ToolModule/ToolRegistry, ToolScreen, theme, pickers, rows
  NexDocs/      Documents tools            (ToolCategory.documents)
  NexArchive/   Archives + Files tab       (ToolCategory.archives; FilesBrowserView is the Files tab)
  NexMedia/     Media tools                (ToolCategory.media)
  NexNet/       Network tools              (ToolCategory.network)
  NexDev/       Developer and text tools   (ToolCategory.developer)
  NexEveryday/  Everyday tools             (ToolCategory.everyday)
  NexDevice/    Device and diagnostics     (ToolCategory.device)
UITests/                  UI tour: screenshots of every screen (CI artifact)
tools/ci/                 CI scripts (build_ipa.sh, test.sh, common.sh)
tools/source/             GitHub Release + Flarestore source publishing
project.yml               XcodeGen (the .xcodeproj is generated, never committed)
VERSION                   major.minor; CI appends the run number
```

Dependency direction: feature packages → NexUI → NexCore. Feature packages never import each other;
anything two groups share goes into NexCore (logic) or NexUI (views).

## Tools

A tool = `ToolInfo` (id, title, subtitle, SF Symbol, category, search keywords) + a SwiftUI view, wrapped in a
`ToolDescriptor`. Each package has one `<Package>Module: ToolModule` that lists its tools. The app registers
all modules once at launch (`ToolRegistry.shared`), so a new tool appears in Tools, Search, Favorites, Recents,
History and widgets without touching the app target.

Tool ids are `"<category>.<lowercase-name>"` (e.g. `documents.hash`). They are stored in favorites, history
and deep links: never rename one.

## Job engine (NexCore/Jobs.swift)

Work that takes time or produces files is a `ToolOperation` with Codable `Options`:

- `JobRunner.shared.run(op, options:, title:, summary:)` runs it off the main thread, shows progress in the
  app-wide banner, supports cancel, and writes a `HistoryRecord` (options JSON, outputs, duration, status).
- `JobContext.workspace` is a private temp folder, deleted after the job. Write results there and `commit`
  them into the output folder (atomic move, never overwrites unless asked).
- Report progress with `context.report(fraction, message)`, call `context.checkCancellation()` in loops.
- Stream big files (chunks), never load them whole: target is a 10 GB archive and a 4 GB video.

Live tools (results update while typing) may call the operation directly without the runner, so History
isn't flooded (the Hash tool's text mode does this).

## Data and sync

`LibraryStores.shared` holds favorites, recents, history and presets as `RecordStore`s: JSON files in
Application Support with tombstones and last-edit-wins merge (`RecordMerge`), ready for sync. Sync plan A
(an iCloud Drive folder the user picks) or plan B (iCloud container) is decided from the Capability Check
report. Settings are `@AppStorage` keys declared in `SettingsKey` with defaults.

## Files

- Documents is visible in the Files app. Results go to `Documents/NexUtility Output` by default.
- `Documents/Inbox` collects files from the share extension (via the App Group), Open In, Paste and Import.
- Files from outside the app: wrap access in `SecurityScoped.access(url) { ... }`.

## Signing realities

The IPA is unsigned; Flarestore signs it with Marvi's certificate. Entitlements are written by `ldid` in
`tools/ci/build_ipa.sh` from `tools/ci/entitlements/*.plist`. The main app only asks for entitlements the
profile is known to grant (one it lacks can stop the app from launching). `NexUtility-Check.ipa` asks for
everything else (App Group, iCloud, Wi-Fi info, multicast, NFC); its Settings › Capability Check report says
what survives. Code must always cope with a missing App Group (`AppGroup.container == nil`) or iCloud.

## UI rules

- Dark is the default and the design target; check light mode too. Accent colour comes from Settings.
- Every tool uses `ToolScreen` (input / options / result + Run). iPhone: one column with a sticky Run
  button. iPad: input and result side by side, options in the inspector.
- No placeholders or "coming soon" in a finished tool. Errors are shown in the result area, in plain words.
- Dynamic Type, VoiceOver labels, keyboard shortcuts (⌘↩ runs, ⌘O opens files, ⌘D favorites).
