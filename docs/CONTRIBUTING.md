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

## Rules

- Tool id: `"<category>.<lowercase-name-with-dashes>"`, unique, never renamed.
- Title in Title Case, subtitle one line saying what it does, keywords = synonyms and format names people
  will search for.
- Only edit files of your own package. Changes to NexCore, NexUI, App/ or CI affect every thread: keep them
  small, backward compatible, and mention them in the commit message.
- No fun tools or mini games. No locking features (App Lock, Face ID locks). Skip what iOS already does well.
- Commit messages say what changed for the user. Add a line to docs/CHANGELOG.md under the top entry.

## Local checks without a Mac

CI is the compiler. Before pushing, at least check brace balance and read `git diff`. Failures show up in the
"Build" workflow: `gh run list -R Diam0ndNEX/NexUtility` and `gh run view <id> --log-failed`.
