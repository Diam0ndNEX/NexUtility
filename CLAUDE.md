# NexUtility: notes for Claude

- Owner: Marvi (GitHub Diam0ndNEX). Works from iPhone/iPad, no Mac. CI is the compiler.
- Never check, mention or ask about the repo's visibility.
- Public history: never commit secrets, tokens, certificates, provisioning profiles or personal data.
- Read docs/ARCHITECTURE.md and docs/CONTRIBUTING.md before changing code. Add tools only inside the feature
  package for their group; App/, NexCore, NexUI and CI are shared foundation.
- Scope: no fun tools, no mini games, no locking features. Appearance Dark (default) / Light / System.
- Push to main = new version (VERSION major.minor + run number), release with NexUtility.ipa and
  NexUtility-Check.ipa, Flarestore source on the `source` branch (raw URL). Never give Flarestore a github.com
  URL: it switches to a GitHub-releases view.
- Workflow: `.github/workflows/build.yml` (jobs: Device IPA, Tests iphone/ipad, Release). Watch with
  `gh run list -R Diam0ndNEX/NexUtility -L 3` and `gh run view <id> --log-failed`; fix the first error only.
- UI tour screenshots: artifact `screenshots-iphone` / `screenshots-ipad` of each run. Look at them after UI changes.
- Entitlements: tools/ci/entitlements. Main app only gets keys Capability Check proved survive signing.
