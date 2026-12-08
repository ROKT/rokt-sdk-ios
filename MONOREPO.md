# Monorepo layout

This repository is the **canonical** home for the Rokt iOS SDK (`Rokt-Widget`) and includes a **git subtree** copy of:

- [`Packages/rokt-payment-extension-ios/`](Packages/rokt-payment-extension-ios/) → mirrored to [ROKT/rokt-payment-extension-ios](https://github.com/ROKT/rokt-payment-extension-ios)

The SDK depends on **RoktUXHelper** via [`rokt-ux-helper-ios`](https://github.com/ROKT/rokt-ux-helper-ios): see [`Package.swift`](Package.swift) and `Rokt-Widget.podspec`.

[`Packages/matrix.json`](Packages/matrix.json) lists the packages to test with Swift Package Manager
and mirror on release. Add a new object to the array to onboard another subtree mirror.

## Matrix fields

| Field                    | Purpose                                                                      |
| ------------------------ | ---------------------------------------------------------------------------- |
| `name`                   | Job label / `git subtree` split branch suffix                                |
| `local_path`             | Package test directory and prefix for `git subtree split`                    |
| `dest_org`, `dest_repo`  | Mirror GitHub `owner/repo`                                                   |
| `changelog_file`         | Changelog used for mirror GitHub release notes (usually root `CHANGELOG.md`) |
| `mirror_force_push_main` | If `true`, `git push --force` to mirror `main` (one-time / recovery only)    |

The matrix must stay a **non-empty** JSON array so the mirror matrix job has at least one leg.

## Single ecosystem version

**Root `VERSION` is the single source of truth.** On every release, the same semver is written to:

- `VERSION` (Rokt-Widget)
- `Packages/rokt-payment-extension-ios/VERSION`
- `Rokt-Widget.podspec` and `RoktPaymentExtension.podspec` (`s.version` for the widget and payment extension)

`Rokt-Widget.podspec` declares **`RoktUXHelper`** for CocoaPods (see podspec); that library is released from [`rokt-ux-helper-ios`](https://github.com/ROKT/rokt-ux-helper-ios).

The mirrored payment extension's GitHub release uses **the same version** as `rokt-sdk-ios`.

## Swift Package Manager

Partners consume **RoktUXHelper** from [`github.com/ROKT/rokt-ux-helper-ios`](https://github.com/ROKT/rokt-ux-helper-ios) (SPM or CocoaPods). This repo resolves it as a **remote** Swift package dependency (`Package.swift`).

## Pull request checks

[Pull Request](.github/workflows/pull-request.yml) runs **`xcodebuild test`** from the root of each [`Packages/matrix.json`](Packages/matrix.json) `local_path` for mirrored packages (same pattern as [mParticle kit SPM tests](https://github.com/mParticle/mparticle-apple-sdk/blob/main/.github/workflows/build-kits.yml)), alongside the root `Rokt-Widget` SPM tests and Example scheme tests.

**Periphery** (`.periphery.yml`) sets `exclude_tests: true` and excludes **`RoktPaymentExtension`** (and its test target) so the Example app does not produce false positives for that vendored kit.

## Release flow

1. **Draft**: [Release – Draft](.github/workflows/release-draft.yml) — bump type only. Opens a PR that bumps the ecosystem version everywhere above and updates the root `CHANGELOG.md` (with `kits-path: Packages` for scoped entries).
2. **Publish**: [Release – Publish](.github/workflows/release-publish.yml) runs when **`VERSION`** (root) changes on `main` / `maintenance/*`.

**Release – Publish** (same commit / same version):

- GitHub release + XCFramework on **this** repo (`rokt-sdk-ios`).
- Each package in `Packages/matrix.json` runs a parallel mirror job: split the subtree, push it and
  create a GitHub release in the mirror with the root `VERSION` as its tag.
- On `main`, a successful GitHub release and package mirror trigger the demo app release.

The podspecs remain in the repository for CocoaPods compatibility. The GitHub Actions workflows no
longer lint podspecs or publish new versions to CocoaPods trunk. Existing installs that use previously
published versions are unchanged.

### GitHub App access

The release GitHub App (`SDK_RELEASE_GITHUB_CLIENT_ID` / `SDK_RELEASE_GITHUB_APP_PRIVATE_KEY`) must have **contents: write** on `rokt-payment-extension-ios` under **ROKT** for subtree mirroring. It also needs:

- **contents: write** and **pull-requests: write** on `marketing`, where the release-notes job opens its pull request.
- **contents: write** on `rokt-demo-ios`, for the demo release dispatch.
- **contents: write** and **pull-requests: write** on `rokt-sdk-ios`, for the maintenance trunk upgrade pull requests.

Both GitHub App secrets live in the **`release`** environment, which allows only `main` and maintenance branches listed by exact name. When you cut a new `maintenance/<major>.x`, add it to that environment's deployment branches, or its Release – Publish run stops at **Create GitHub release (Rokt-Widget)**, before it creates the tag or publishes anything. Add the branch, then re-run the failed jobs.

### First-time subtree mirror

If a mirror’s `main` is not subtree-compatible, a **one-time** force-push may be required. Prefer an empty mirror or subtree-only history for the first automated push.

## Updating the payment subtree from upstream

```bash
git subtree pull --prefix=Packages/rokt-payment-extension-ios https://github.com/ROKT/rokt-payment-extension-ios.git main --squash
```

Resolve conflicts, align versions with root `VERSION` if needed, then merge.

## Related pattern

Similar in spirit to [mParticle’s Apple SDK monorepo](https://github.com/mParticle/mparticle-apple-sdk) (subtree split and mirroring), with **one shared semver** for the Rokt iOS SDK and its mirrored payment extension.
