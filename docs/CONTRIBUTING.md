# Adding a tool to NexUtility

Read docs/ARCHITECTURE.md first. Each feature group lives in its own package, so parallel work on different
groups never touches the same files.

## Steps

1. Pick the package for the tool's group (Documents → `Packages/NexDocs`, etc.).
2. Create `Packages/<Package>/Sources/<Package>/Tools/<ToolName>/` with:
   - `<ToolName>Operation.swift`: the logic as a `ToolOperation` (or plain functions for instant tools).
     No SwiftUI here, so it is easy to test.
   - `<ToolName>Tool.swift`: `enum <ToolName>Tool { static let id; static let info: ToolInfo;
     static var descriptor: ToolDescriptor }` and the view, built on `ToolScreen`.
3. Add one line `<ToolName>Tool.descriptor,` to the `tools` array in `<Package>Module.swift`.
4. Add tests in `Packages/<Package>/Tests/<Package>Tests/` (Swift Testing): known vectors, edge cases,
   cancellation, big inputs where relevant. The module test already checks ids and metadata.
5. Third-party libraries: add them to that package's `Package.swift` only.
6. Need a permission text (camera, mic, Bluetooth...)? They are already declared in `project.yml`; ask
   before adding a new one. Need a new entitlement? It must go through Capability Check first.
7. Push to main. CI builds the IPA, runs every package's tests and the UI tour, publishes the release and
   updates the Flarestore source. Check the screenshots artifact for your screen.

Reference implementation: `Packages/NexDocs/Sources/NexDocs/Tools/Hash/` (operation + view + tests).

## Shared hooks (already wired, use them instead of editing App/)

- **Shortcuts:** put App Intents in your package (own files). `<Package>IntentsPackage` already exists in each
  package and is listed in `App/Sources/AppIntentsPackages.swift`. Only one `AppShortcutsProvider` may exist in
  the app: ask the foundation thread to add phrases.
- **Background jobs:** `JobRunner.shared.run(op, options:, title:, background: true) { ... }` keeps a long job
  running off-screen with a system Live Activity (BGContinuedProcessingTask), falling back to a short grace
  period. Report progress often: iOS stops tasks that show no progress.
- **Screenshots:** the UI tour (App/Sources/Shell/TourCamera.swift, run by tools/ci/test.sh) visits every
  registered tool automatically, about 1.6 s each, and renders screenshot `tool-<id>`. Read
  `DemoMode.isActive` (launch argument `-NexDemoData YES`) to preload sample input so the screenshot shows
  real content. Write demo files only inside the app's own folders.
- **Info.plist:** permission texts, `UIBackgroundModes` (audio, processing), 120 Hz
  (`CADisableMinimumFrameDurationOnPhone`) and the background-task identifiers are in `project.yml`.

## Rules

- Tool id: `"<category>.<lowercase-name-with-dashes>"`, unique, never renamed.
- Title in Title Case, subtitle one line saying what it does, keywords = synonyms and format names people
  will search for.
- Only edit files of your own package. Changes to NexCore, NexUI, App/ or CI affect every thread: keep them
  small, backward compatible, and mention them in the commit message.
- No fun tools or mini games. No locking features (App Lock, Face ID locks). Skip what iOS already does well.
- Commit messages say what changed for the user. Add a line to docs/CHANGELOG.md under the top entry.

## CI and Mac runners

Mac runners are scarce on this account, so: draft PRs don't build on push. Get a compile + unit test check of
your branch on demand with
`gh api -X POST repos/Diam0ndNEX/NexUtility/actions/workflows/build.yml/dispatches -f ref=<branch>`,
or mark the PR ready for review (it then checks on every push). A newer run on the same branch cancels the
older one. Batch your changes: one check per meaningful step, not per small commit. Only main builds the
IPA, runs the iPhone + iPad UI tour and publishes.

## Local checks without a Mac

CI is the compiler. Before pushing, at least check brace balance and read `git diff`. Failures show up in the
"Build" workflow: `gh run list -R Diam0ndNEX/NexUtility` and `gh run view <id> --log-failed`.
