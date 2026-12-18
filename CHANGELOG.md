<!-- markdownlint-disable MD024 -->

# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/2.0.0.html).

## [Unreleased]

## [5.8.0] - 2026-12-18

### Core

#### Added

- Support deferred attribute invalidation via token

#### Fixed

- Write cache JSON atomically and read unmapped
- Disable auto-retry on card purchase POST
- Harden event batching, queueing, sessions, and timeouts

#### Changed

- Wait for overlay transitions to settle in cache-execute UI test
- Bump the major group across 2 directories with 2 updates
- Isolate event recorder in duplicate async POST unit test

## [5.7.0] - 2026-12-15

### Core

#### Added

- Support deferred attribute preparation in RoktLayout
- Retain and send cart session token
- Report UX helper and mParticle wrapper versions on every request

### Kits

#### Rokt-payment-extension-ios

##### Changed

- Remove agent instruction files

## [5.6.3] - 2026-12-11

### Core

#### Fixed

- Pin the example app's payment extension to 5.x, not the current release

#### Changed

- Remove Dependabot config from the private-source public mirrors
- Wait for the commit's pact before the release contract check
- Stop publishing and checking the pact from GitHub Actions

### Kits

#### Kits

##### Changed

- Retire CocoaPods lint and publishing

#### Rokt-payment-extension-ios

##### Fixed

- Require RoktUXHelper 2.2.1 and RoktContracts 2.1.0

##### Changed

- Release v5.6.2

## [5.6.2] - 2026-12-10

### Core

#### Fixed

- Pin the example app's payment extension to 5.x, not the current release

#### Changed

- Remove Dependabot config from the private-source public mirrors
- Wait for the commit's pact before the release contract check

### Kits

#### Kits

##### Changed

- Retire CocoaPods lint and publishing

#### Rokt-payment-extension-ios

##### Fixed

- Require RoktUXHelper 2.2.1 and RoktContracts 2.1.0

## [5.6.1] - 2026-12-07

### Core

#### Fixed

- Reuse the API session and close the ones it replaces ([#376](https://github.com/ROKT/rokt-sdk-ios/pull/376))
- Send payment and order details instead of serving a cached experience

#### Changed

- Bump peter-evans/create-pull-request from 8.1.2 to 8.1.3 ([#375](https://github.com/ROKT/rokt-sdk-ios/pull/375))
- Count recorded placement events ([#377](https://github.com/ROKT/rokt-sdk-ios/pull/377))
- Check the consumer contract against production before a release ([#381](https://github.com/ROKT/rokt-sdk-ios/pull/381))
- Add a version bump script for releases
- Require Rokt UX Helper 2.2.0 and DcuiSchema 2.12.0
- Open iOS release notes pull requests in ROKT/marketing
- Bump the minor-and-patch group in /.github/workflows with 3 updates
- Create the iOS notes folder before moving release notes

## [5.6.0] - 2026-11-20

### Core

#### Changed

- Start Release – Publish on VERSION changes only ([#372](https://github.com/ROKT/rokt-sdk-ios/pull/372))

### Kits

#### Rokt-payment-extension-ios

##### Added

- Add Rokt.setPrivacyControl with opt-out precedence ([#373](https://github.com/ROKT/rokt-sdk-ios/pull/373))

## [5.5.6] - 2026-11-19

### Core

#### Fixed

- Deduplicate layout impressions when a cached layout is shown again ([#370](https://github.com/ROKT/rokt-sdk-ios/pull/370))
- Report a failed init only when it gives up ([#353](https://github.com/ROKT/rokt-sdk-ios/pull/353))

#### Changed

- Create the release tag on the released commit ([#368](https://github.com/ROKT/rokt-sdk-ios/pull/368))
- Bump peter-evans/create-pull-request from 8.1.1 to 8.1.2 ([#365](https://github.com/ROKT/rokt-sdk-ios/pull/365))
- Bump softprops/action-gh-release from 3.0.3 to 3.0.4 ([#366](https://github.com/ROKT/rokt-sdk-ios/pull/366))
- Run the CocoaPods publish jobs in the release environment ([#367](https://github.com/ROKT/rokt-sdk-ios/pull/367))
- Bump zizmorcore/zizmor-action from 0.8.0 to 0.8.1 ([#364](https://github.com/ROKT/rokt-sdk-ios/pull/364))
- Upgrade trunk ([#361](https://github.com/ROKT/rokt-sdk-ios/pull/361))
- Run the release GitHub App jobs in a release environment ([#363](https://github.com/ROKT/rokt-sdk-ios/pull/363))
- Bump zizmorcore/zizmor-action from 0.7.1 to 0.8.0 ([#362](https://github.com/ROKT/rokt-sdk-ios/pull/362))
- Keep releases green when the CocoaPods trunk push fails ([#359](https://github.com/ROKT/rokt-sdk-ios/pull/359))
- Report coverage in a pull request comment ([#357](https://github.com/ROKT/rokt-sdk-ios/pull/357))
- Bump zizmorcore/zizmor-action from 0.6.4 to 0.7.1 ([#355](https://github.com/ROKT/rokt-sdk-ios/pull/355))
- Remove Codecov ([#356](https://github.com/ROKT/rokt-sdk-ios/pull/356))
- Bump actions/create-github-app-token from 3.2.0 to 3.3.0 ([#354](https://github.com/ROKT/rokt-sdk-ios/pull/354))
- Bump actions/upload-artifact from 7.0.1 to 7.0.2 ([#351](https://github.com/ROKT/rokt-sdk-ios/pull/351))
- Bump actions/download-artifact from 8.0.1 to 8.0.2 ([#350](https://github.com/ROKT/rokt-sdk-ios/pull/350))

### Kits

#### Kits

##### Changed

- Stop force-pushing the payment extension mirror ([#369](https://github.com/ROKT/rokt-sdk-ios/pull/369))

#### Rokt-payment-extension-ios

##### Changed

- Add CODEOWNERS to the payment extension mirror ([#360](https://github.com/ROKT/rokt-sdk-ios/pull/360))

## [5.5.5] - 2026-10-14

### Core

#### Fixed

- Retry a failed init over several minutes with growing waits ([#349](https://github.com/ROKT/rokt-sdk-ios/pull/349))
- Send the App Tracking Transparency status on offers requests ([#347](https://github.com/ROKT/rokt-sdk-ios/pull/347))
- Request placements once in the table-based order complete screen ([#348](https://github.com/ROKT/rokt-sdk-ios/pull/348))

## [5.5.4] - 2026-10-12

### Core

#### Fixed

- Reset session and pending events when the account changes ([#345](https://github.com/ROKT/rokt-sdk-ios/pull/345))

## [5.5.3] - 2026-10-06

### Core

#### Fixed

- Route Rokt iOS diagnostics to native logging ([#343](https://github.com/ROKT/rokt-sdk-ios/pull/343))
- Run Apple Pay capability check off the main thread and cache it ([#341](https://github.com/ROKT/rokt-sdk-ios/pull/341))

## [5.5.2] - 2026-10-02

### Core

#### Fixed

- Scope cached plugin view state to the response that created it ([#335](https://github.com/ROKT/rokt-sdk-ios/pull/335))
- Harden GitHub Actions workflow security ([#331](https://github.com/ROKT/rokt-sdk-ios/pull/331))

#### Changed

- Upgrade trunk ([#338](https://github.com/ROKT/rokt-sdk-ios/pull/338))
- Bump zizmorcore/zizmor-action from 0.5.7 to 0.6.4 ([#337](https://github.com/ROKT/rokt-sdk-ios/pull/337))
- Make CLAUDE.md an import instead of a symlink ([#336](https://github.com/ROKT/rokt-sdk-ios/pull/336))
- Bump codecov/codecov-action from 7.0.0 to 7.1.1 ([#333](https://github.com/ROKT/rokt-sdk-ios/pull/333))
- Bump actions/checkout from 6.0.3 to 7.0.1 ([#334](https://github.com/ROKT/rokt-sdk-ios/pull/334))
- Inherit org default PR template ([#332](https://github.com/ROKT/rokt-sdk-ios/pull/332))
- Bump dorny/paths-filter from 4.0.1 to 4.0.3 ([#329](https://github.com/ROKT/rokt-sdk-ios/pull/329))
- Bump trunk-io/trunk-action/upgrade from 1.3.1 to 2.0.0 ([#328](https://github.com/ROKT/rokt-sdk-ios/pull/328))

## [5.5.1] - 2026-09-14

### Core

#### Fixed

- Deliver EmbeddedSizeChanged 0 when an embedded placement closes ([#326](https://github.com/ROKT/rokt-sdk-ios/pull/326))
- Keep cache and font file names inside their own directories ([#321](https://github.com/ROKT/rokt-sdk-ios/pull/321))
- Bound server-supplied Retry-After and session expiry values before conversion ([#318](https://github.com/ROKT/rokt-sdk-ios/pull/318))
- Stop caching a response from wiping the experience view state ([#310](https://github.com/ROKT/rokt-sdk-ios/pull/310))

#### Changed

- Give the cache-write wait time on loaded runners ([#324](https://github.com/ROKT/rokt-sdk-ios/pull/324))
- Trim AGENTS.md to the non-derivable core and add CLAUDE.md ([#308](https://github.com/ROKT/rokt-sdk-ios/pull/308))

### Kits

#### Rokt-payment-extension-ios

##### Fixed

- Confirm Afterpay through the extension-owned Stripe client ([#319](https://github.com/ROKT/rokt-sdk-ios/pull/319))

## [5.5.0] - 2026-09-09

### Core

#### Added

- Integrate product carousel responses ([#307](https://github.com/ROKT/rokt-sdk-ios/pull/307))

#### Fixed

- Expire the session id sent on diagnostics and timings headers ([#316](https://github.com/ROKT/rokt-sdk-ios/pull/316))
- Disable HTTP cookies on SDK network requests ([#315](https://github.com/ROKT/rokt-sdk-ios/pull/315))

#### Changed

- Add deterministic safe-change approval ([#306](https://github.com/ROKT/rokt-sdk-ios/pull/306))
- Bump trunk-io/trunk-action from 1.3.1 to 2.0.0 ([#313](https://github.com/ROKT/rokt-sdk-ios/pull/313))
- Bump softprops/action-gh-release from 3.0.0 to 3.0.3 ([#314](https://github.com/ROKT/rokt-sdk-ios/pull/314))

## [5.4.1] - 2026-09-03

### Core

#### Fixed

- Always disable safe-area insets for embedded placements ([#311](https://github.com/ROKT/rokt-sdk-ios/pull/311))

#### Changed

- Enforce declared dependencies at compile time and in CI ([#302](https://github.com/ROKT/rokt-sdk-ios/pull/302))
- Bump zizmorcore/zizmor-action from 0.5.6 to 0.5.7 ([#211](https://github.com/ROKT/rokt-sdk-ios/pull/211))
- Upgrade trunk ([#309](https://github.com/ROKT/rokt-sdk-ios/pull/309))

## [5.4.0] - 2026-08-21

### Core

#### Added

- Update sharing session token in hybrid apps ([#280](https://github.com/ROKT/rokt-sdk-ios/pull/280))
- Support RoktUXHelper 2.0.0 response and event formats ([#279](https://github.com/ROKT/rokt-sdk-ios/pull/279))
- Add clearSession() for self-service terminals ([#298](https://github.com/ROKT/rokt-sdk-ios/pull/298))

#### Fixed

- Declare DcuiSchema explicitly and pin it in sync with ux-helper ([#301](https://github.com/ROKT/rokt-sdk-ios/pull/301))
- Declare dcui-swift-schema dependency explicitly ([#300](https://github.com/ROKT/rokt-sdk-ios/pull/300))

#### Changed

- Correct the mParticle note on clearSession ([#303](https://github.com/ROKT/rokt-sdk-ios/pull/303))
- Session management guidance for self-service terminals ([#299](https://github.com/ROKT/rokt-sdk-ios/pull/299))

## [5.3.4] - 2026-08-18

### Core

#### Fixed

- Synchronise access to the shared HTTP client session ([#296](https://github.com/ROKT/rokt-sdk-ios/pull/296))

#### Changed

- Fix the remaining two UI test flake mechanisms ([#294](https://github.com/ROKT/rokt-sdk-ios/pull/294))

## [5.3.3] - 2026-08-14

### Core

#### Fixed

- Keep persisted real-time events out of the host app's documents ([#292](https://github.com/ROKT/rokt-sdk-ios/pull/292))
- Create the real-time event store directory before writing to it ([#291](https://github.com/ROKT/rokt-sdk-ios/pull/291))
- Recover from a failed init instead of staying uninitialised ([#285](https://github.com/ROKT/rokt-sdk-ios/pull/285))
- Multicast Rokt.globalEvents so kit and client can both subscribe ([#284](https://github.com/ROKT/rokt-sdk-ios/pull/284))

#### Changed

- Cover the init recovery guards and the performPost retry branch ([#288](https://github.com/ROKT/rokt-sdk-ios/pull/288))
- Fix flaky UI tests caused by per-assertion wait budgets ([#290](https://github.com/ROKT/rokt-sdk-ios/pull/290))
- Centralize the transient transport failure allowlist ([#286](https://github.com/ROKT/rokt-sdk-ios/pull/286))
- Add workflow_dispatch to the Pull Request workflow ([#289](https://github.com/ROKT/rokt-sdk-ios/pull/289))

## [5.3.2] - 2026-08-13

### Core

#### Removed

- Update to Session Token (#275) ([#277](https://github.com/ROKT/rokt-sdk-ios/pull/277))

#### Added

- Log public API usage as INFO diagnostics ([#276](https://github.com/ROKT/rokt-sdk-ios/pull/276))
- Append sessionId to every RoktLogger line ([#282](https://github.com/ROKT/rokt-sdk-ios/pull/282))
- Update to Session Token ([#275](https://github.com/ROKT/rokt-sdk-ios/pull/275))

#### Fixed

- Font storage migration and enospace guard ([#281](https://github.com/ROKT/rokt-sdk-ios/pull/281))
- Use Pact branch selector in Release Draft gate ([#278](https://github.com/ROKT/rokt-sdk-ios/pull/278))
- Add contract check to Release Draft and rename PR gate ([#271](https://github.com/ROKT/rokt-sdk-ios/pull/271))
- Pin hosted SwiftUI view to bottom of RoktEmbeddedView ([#273](https://github.com/ROKT/rokt-sdk-ios/pull/273))
- Skip Dependabot-incompatible jobs on Dependabot PRs ([#270](https://github.com/ROKT/rokt-sdk-ios/pull/270))

#### Changed

- Upgrade trunk ([#274](https://github.com/ROKT/rokt-sdk-ios/pull/274))
- Collapse Select*/Render* offers double-model into one encoder ([#260](https://github.com/ROKT/rokt-sdk-ios/pull/260))
- Deepen coverage for background flush and pending event store ([#272](https://github.com/ROKT/rokt-sdk-ios/pull/272))
- Upgrade trunk ([#227](https://github.com/ROKT/rokt-sdk-ios/pull/227))

## [5.3.1] - 2026-07-29

### Core

#### Fixed

- Always settle font batch and recover unreadable cached fonts ([#267](https://github.com/ROKT/rokt-sdk-ios/pull/267))
- Restore MOCK UI tests (fail-fast job + network wiring + per-execute event de-dup) ([#264](https://github.com/ROKT/rokt-sdk-ios/pull/264))
- Add iOS Data Protection to persisted event stores ([#261](https://github.com/ROKT/rokt-sdk-ios/pull/261))
- Send partner app version on v2/init request ([#265](https://github.com/ROKT/rokt-sdk-ios/pull/265))
- Populate interaction type for user interactions ([#262](https://github.com/ROKT/rokt-sdk-ios/pull/262))

#### Changed

- Assert partner app headers on txn endpoints ([#266](https://github.com/ROKT/rokt-sdk-ios/pull/266))
- Drop unused Equatable from Select\* offers DTOs ([#259](https://github.com/ROKT/rokt-sdk-ios/pull/259))
- Gate Mock offline transports out of release builds ([#258](https://github.com/ROKT/rokt-sdk-ios/pull/258))
- Backfill missing 5.3.0 changelog section ([#257](https://github.com/ROKT/rokt-sdk-ios/pull/257))

## [5.3.0] - 2026-07-17

### Core

#### Added

- Introduce the v2 transactions architecture for init, offers, and events ([#255](https://github.com/ROKT/rokt-sdk-ios/pull/255))

## [5.2.6] - 2026-07-07

### Core

#### Removed

- Roll back example app minimum iOS deployment target to 15.0 ([#228](https://github.com/ROKT/rokt-sdk-ios/pull/228))

#### Added

- Add Stripe Payment Retry Logic ([#204](https://github.com/ROKT/rokt-sdk-ios/pull/204))

#### Fixed

- Store font files and font cache metadata in the Caches directory instead of Documents, avoiding write failures when Documents is unavailable (e.g. background or locked device) ([#235](https://github.com/ROKT/rokt-sdk-ios/pull/235))
- Downgrade font cache metadata diagnostics to informational severity since cache write failures do not block placement rendering ([#235](https://github.com/ROKT/rokt-sdk-ios/pull/235))
- Retryable Stripe Support ([#229](https://github.com/ROKT/rokt-sdk-ios/pull/229))
- Use iPhone 17 Pro simulator in pull-request workflow ([#232](https://github.com/ROKT/rokt-sdk-ios/pull/232))

#### Changed

- Bump minimum RoktUXHelper to 0.13.0 ([#231](https://github.com/ROKT/rokt-sdk-ios/pull/231))
- Collect Codecov coverage for monorepo subtree packages ([#197](https://github.com/ROKT/rokt-sdk-ios/pull/197))

## [5.2.5] - 2026-06-18

### Core

#### Fixed

- Keep in-app browser open for internal links on the last offer ([#205](https://github.com/ROKT/rokt-sdk-ios/pull/205))

### Kits

#### Rokt-payment-extension-ios

##### Changed

- Remove mirror-only scaffolding from rokt-payment-extension-ios ([#198](https://github.com/ROKT/rokt-sdk-ios/pull/198))

## [5.2.4] - 2026-06-16

### Core

#### Added

- Add Card Forwarding Retry Support ([#194](https://github.com/ROKT/rokt-sdk-ios/pull/194))
- Parse experience once and report performance metrics ([#195](https://github.com/ROKT/rokt-sdk-ios/pull/195))
- Offer Retry on PayPal Cancel or Payment Failure ([#191](https://github.com/ROKT/rokt-sdk-ios/pull/191))

#### Changed

- Bump codecov/codecov-action from 6.0.1 to 7.0.0 ([#193](https://github.com/ROKT/rokt-sdk-ios/pull/193))
- Bump actions/checkout from 6.0.2 to 6.0.3 ([#190](https://github.com/ROKT/rokt-sdk-ios/pull/190))

### Kits

#### Kits

##### Fixed

- Correct Rokt-Payment-Extension-iOS history ([#199](https://github.com/ROKT/rokt-sdk-ios/pull/199))

## [5.2.3] - 2026-06-03

### Core

#### Added

- Add v2/sessions/init consumer pact for iOS SDK ([#183](https://github.com/ROKT/rokt-sdk-ios/pull/183))
- Consumer pact publishing + advisory can-i-deploy ([#179](https://github.com/ROKT/rokt-sdk-ios/pull/179))
- Send paymentMethod and paymentProvider in cart initialize-purchase ([#168](https://github.com/ROKT/rokt-sdk-ios/pull/168))

#### Fixed

- Send payment method under paymentMethodType key ([#178](https://github.com/ROKT/rokt-sdk-ios/pull/178))
- Update Paypal Flow to SFSafari from WKWeb ([#175](https://github.com/ROKT/rokt-sdk-ios/pull/175))

#### Changed

- Bump minimum RoktUXHelper to 0.11.0 ([#187](https://github.com/ROKT/rokt-sdk-ios/pull/187))
- Upgrade trunk ([#181](https://github.com/ROKT/rokt-sdk-ios/pull/181))
- Public-repo confidentiality + changelog automation guidance ([#177](https://github.com/ROKT/rokt-sdk-ios/pull/177))
- Remove unused id-token: write from pull-request workflow ([#176](https://github.com/ROKT/rokt-sdk-ios/pull/176))
- Bump zizmorcore/zizmor-action from 0.5.3 to 0.5.6 ([#173](https://github.com/ROKT/rokt-sdk-ios/pull/173))
- Bump codecov/codecov-action from 6.0.0 to 6.0.1 ([#172](https://github.com/ROKT/rokt-sdk-ios/pull/172))
- Add V2EventsClient + consumer pact for /v2/sessions/events ([#171](https://github.com/ROKT/rokt-sdk-ios/pull/171))
- Scaffold consumer-driven contracts against transactions-api v2 ([#169](https://github.com/ROKT/rokt-sdk-ios/pull/169))

### Extensions

#### Extensions

##### Added

- Convert to Monorepo ([#182](https://github.com/ROKT/rokt-sdk-ios/pull/182))

## [5.2.2] - 2026-05-19

### Fixed

- Preserve address line 2 in cart initialize-purchase ([#163](https://github.com/ROKT/rokt-sdk-ios/pull/163))

### Changed

- Update Rokt payment dependencies ([#166](https://github.com/ROKT/rokt-sdk-ios/pull/166))
- Bump actions/create-github-app-token from 3.1.1 to 3.2.0 ([#165](https://github.com/ROKT/rokt-sdk-ios/pull/165))
- Bump trunk-io/trunk-action from 1.2.4 to 1.3.1 ([#164](https://github.com/ROKT/rokt-sdk-ios/pull/164))

## [5.2.1] - 2026-05-12

### Fixed

- Report payment extension failures in diagnostics ([#160](https://github.com/ROKT/rokt-sdk-ios/pull/160))
- Send contact names to payment extensions ([#159](https://github.com/ROKT/rokt-sdk-ios/pull/159))
- Forward payment return URLs to SDK ([#157](https://github.com/ROKT/rokt-sdk-ios/pull/157))

### Changed

- Update Rokt payment package versions ([#161](https://github.com/ROKT/rokt-sdk-ios/pull/161))
- Stabilize mocked UI tests ([#158](https://github.com/ROKT/rokt-sdk-ios/pull/158))

## [5.2.0] - 2026-05-07

### Added

- CNAME support ([#148](https://github.com/ROKT/rokt-sdk-ios/pull/148))
- Enrich available payment methods ([#155](https://github.com/ROKT/rokt-sdk-ios/pull/155))
- Add Shoppable Ads demo ([#129](https://github.com/ROKT/rokt-sdk-ios/pull/129))
- Support built-in card forward payment ([#150](https://github.com/ROKT/rokt-sdk-ios/pull/150))
- Add PayPal Support ([#144](https://github.com/ROKT/rokt-sdk-ios/pull/144))
- Check Shoppable feature flag depending on attribute ([#145](https://github.com/ROKT/rokt-sdk-ios/pull/145))

### Fixed

- Send initialize purchase payment fields in camel case ([#153](https://github.com/ROKT/rokt-sdk-ios/pull/153))

### Changed

- Bump actions/create-github-app-token from 3.0.0 to 3.1.1 ([#154](https://github.com/ROKT/rokt-sdk-ios/pull/154))
- Upgrade trunk ([#151](https://github.com/ROKT/rokt-sdk-ios/pull/151))
- Bump rokt-ux-helper-ios to 0.10.7 ([#152](https://github.com/ROKT/rokt-sdk-ios/pull/152))
- Bump softprops/action-gh-release from 2.6.1 to 3.0.0 ([#146](https://github.com/ROKT/rokt-sdk-ios/pull/146))
- Bump zizmorcore/zizmor-action from 0.5.2 to 0.5.3 ([#147](https://github.com/ROKT/rokt-sdk-ios/pull/147))

## [5.1.0] - 2026-04-24

### Added

- Emit Show/HideLoadingIndicator around /cart/purchase ([#133](https://github.com/ROKT/rokt-sdk-ios/pull/133))
- Source forward-payment fulfillment from transactionData ([#139](https://github.com/ROKT/rokt-sdk-ios/pull/139))
- Add cartItemForwardPayment event handling ([#128](https://github.com/ROKT/rokt-sdk-ios/pull/128))
- Add PaymentExtensionAttributeEnricher to detect extension registration ([#132](https://github.com/ROKT/rokt-sdk-ios/pull/132))
- Add attribute keyAdsExperienceType to signify Shoppable Ads ([#131](https://github.com/ROKT/rokt-sdk-ios/pull/131))
- Add Afterpay payment support ([#130](https://github.com/ROKT/rokt-sdk-ios/pull/130))
- Gate selectShoppableAds on post-purchase feature flags ([#127](https://github.com/ROKT/rokt-sdk-ios/pull/127))

### Fixed

- Bump ux-helper to 0.10.4 and clear instant-purchase state ([#142](https://github.com/ROKT/rokt-sdk-ios/pull/142))
- Pass server totalAmount to payment preparation for Apple Pay ([#141](https://github.com/ROKT/rokt-sdk-ios/pull/141))
- Emit missing Shoppable Ads payment events to partners ([#138](https://github.com/ROKT/rokt-sdk-ios/pull/138))
- SDKE-433 move JSON deserialization to a separate thread ([#137](https://github.com/ROKT/rokt-sdk-ios/pull/137))
- Add layoutsSchemaVersionHeader to initialize request ([#136](https://github.com/ROKT/rokt-sdk-ios/pull/136))
- Add thread safety to FontManager static mutable state ([#124](https://github.com/ROKT/rokt-sdk-ios/pull/124))

### Changed

- Bump peter-evans/create-pull-request from 8.1.0 to 8.1.1 ([#135](https://github.com/ROKT/rokt-sdk-ios/pull/135))
- Bump codecov/codecov-action from 5.5.4 to 6.0.0 ([#134](https://github.com/ROKT/rokt-sdk-ios/pull/134))
- Harden GitHub Actions workflows (artipacked + zizmor CI) ([#123](https://github.com/ROKT/rokt-sdk-ios/pull/123))
- Bump ffurrer2/extract-release-notes from 3.0.0 to 3.1.0 ([#122](https://github.com/ROKT/rokt-sdk-ios/pull/122))
- Bump actions/upload-artifact from 6.0.0 to 7.0.1 ([#121](https://github.com/ROKT/rokt-sdk-ios/pull/121))
- Bump maxim-lobanov/setup-xcode from 1.6.0 to 1.7.0 ([#119](https://github.com/ROKT/rokt-sdk-ios/pull/119))
- Bump softprops/action-gh-release from 2.2.2 to 2.6.1 ([#120](https://github.com/ROKT/rokt-sdk-ios/pull/120))
- Migration guide updates ([#118](https://github.com/ROKT/rokt-sdk-ios/pull/118))

## [5.0.0] - 2026-04-03

### Breaking Changes

- **Source distribution**: SDK now ships as Swift source instead of a pre-built XCFramework for both SPM and CocoaPods
- **iOS 15 minimum**: Deployment target raised from iOS 12 to iOS 15; all `@available(iOS 15, *)` guards removed
- **`execute()` / `execute2step()` / `executeWithEvents()` removed**: Use `selectPlacements()` with a unified `onEvent` callback instead of separate `onLoad`, `onUnLoad`, `onShouldShowLoadingIndicator`, `onShouldHideLoadingIndicator`, and `onEmbeddedSizeChange` callbacks
- **`viewName` → `identifier`**: Renamed across `selectPlacements()`, `events()`, `purchaseFinalized()`, and `RoktLayout`
- **`RoktLayout` parameter changes**: `locationName` → `location`; `identifier` is now required
- **`PlacementOptions` → `RoktPlacementOptions`**: Type renamed
- **`initWith(onInitComplete:)` callback removed**: Use `globalEvents()` to listen for `RoktEvent.InitComplete` instead
- **`setLoggingEnabled(enable:)` removed**: Use `setLogLevel(_:)` for granular log control

For a complete migration walkthrough with before/after code examples, see the [v4 → v5 Migration Guide](MIGRATING.md).

### Changed

- Add trunk security scanning and remove stale Cortex catalog ([#114](https://github.com/ROKT/rokt-sdk-ios/pull/114))
- Bump actions/download-artifact from 7.0.0 to 8.0.1 ([#113](https://github.com/ROKT/rokt-sdk-ios/pull/113))
- Bump actions/create-github-app-token from 2.2.1 to 3.0.0 ([#112](https://github.com/ROKT/rokt-sdk-ios/pull/112))

### Added

- Migration guide for v4 to v5 upgrade ([#115](https://github.com/ROKT/rokt-sdk-ios/pull/115))

## [4.16.4] - 2026-03-30

### Changed

- XCFramework generated from [RoktUXHelper 0.8.3](https://github.com/ROKT/rokt-ux-helper-ios/releases/tag/0.8.3) snapshot
- Bump iOS deployment target from 12.0 to 15.0 to align with RoktUXHelper requirements

## [4.16.3] - 2026-02-23

### Fixed

- Update to [RoktUXHelper 0.8.1](https://github.com/ROKT/rokt-ux-helper-ios/releases/tag/0.8.1) fixing `SignalViewed` events not being emitted — offers now correctly fire viewed events after 50%+ visibility for 1 second
- Fixed critical crash when users tap buttons in SDK layouts caused by invalid UTF-8 encoding in event data
- Fixed thread safety issue in real-time event processing that could cause crashes under high load
- Improved error handling and logging for event storage operations

## [4.16.2] - 2026-02-20

### Fixed

- Fixed caching being silently enabled when building RoktConfig without an explicit CacheConfig

## [4.16.1] - 2026-02-09

### Added

- Add `PlacementOptions` to support passing joint SDK timing data for placement selection

### Fixed

- Remove false positive font diagnostics requests on the first time init

## [4.16.0] - 2026-02-05

### Added

- Add configurable log levels via `Rokt.setLogLevel(_:)`

### Deprecated

- Deprecate `Rokt.setLoggingEnabled(enable:)` in favor of `setLogLevel(_:)`

## [4.15.0] - 2026-01-30

### Added

- Added support for getting and setting session ID. If you use multiple integrations, such as webview and native within your app you can now set session ID so it is maintained across integration types.

### Changed

- Updated timing data capture logic and added `x-rokt-trace-id` header

## [4.14.6] - 2026-01-12

### Fixed

- Fixed thread safety crash when processing platform events

## [4.14.5] - 2025-12-10

### Changed

- Reverted temporary iOS view controller hierarchy changes introduced in 4.14.4.
- RoktUXHelper version [0.7.5](https://github.com/ROKT/rokt-ux-helper-ios/releases/tag/0.7.5)

### Fixed

- Fix ScrollableColumn and ScrollableRow ignoring dimension maxHeight/maxWidth constraints when weight is set

## [4.14.4] - 2025-11-20

### Fixed

- Embedded hosting controller cleanup to remove view controller lifecycle management

## [4.14.3] - 2025-11-06

### Fixed

- Fixed cache attributes being used in place of all attributes

## [4.14.2] - 2025-10-24

### Changed

- RoktUXHelper version 0.7.4
- New animation styles supported in DataImageCarousel

### Fixed

- Fixed ProgressComponent

## [4.14.1] - 2025-09-22

### Fixed

- Fixed thread safety crash in DistributionComponents when transitioning between offers

## [4.14.0] - 2025-08-22

### Fixed

- Handle negative values in `Progression` predicate of `When` component

## [4.13.0] - 2025-08-19

### Changed

- UX Helper version updated to [0.7.0](https://github.com/ROKT/rokt-ux-helper-ios/blob/main/CHANGELOG.md#070---2025-08-19)

## [4.12.1] - 2025-08-08

### Changed

- Add Discover to supported Apple Pay networks

## [4.12.0] - 2025-08-05

### Added

- Add detection of Stripe SDK with Apple Pay capabilities

### Fixed

- Debounce embedded size change events
- Persist `sessionId` from API response regardless of whether layouts are selected

## [4.11.0] - 2025-06-19

### Added

- EmbeddedSizeChanged now gets emitted as an event

### Changed

- FirstPositiveEngagement is now emitted for all execute calls

## [4.10.0] - 2025-05-28

### Added

- Real time events

### Changed

- Enabled DSym on XCFramework export
- Add detection of Apple Pay and if a user is new to Apple Pay
- Sessions are now retained between app restarts

## [4.9.1] - 2025-04-05

### Added

- Explicitly add @objc annotation to support Cart Item Instant Purchase

## [4.9.0] - 2025-04-04

### Added

- Support for openURL passthrough option
- Thank you upsells layout
- Image carousel layout

## [4.8.1] - 2025-02-27

### Fixed

- Limit size dimensions to 2 decimal places to fix precision issue

## [4.8.0] - 2025-02-05

### Removed

- Remove spacing when image download fails

### Fixed

- Fix color mode switch on RichText after progression

## [4.7.0] - 2024-12-17

### Added

- iOS SDK using UXHelper module as rendering engine

### Changed

- Minimum supported iOS version bumped to 12 (deprecated support for iOS 11 & 10)

## [4.6.1] - 2024-10-31

### Fixed

- Fixed regression on weight property
- Flutter embedded overlap fix released behind feature flag
- Fixed carousel height
- Refactored dynamic-height bottomsheet to fix onLoad callback
- Added Flutter iOS arm64 simulator support

## [4.6.0] - 2024-09-27

### Fixed

- Dynamic bottomsheet enhancements
- Fixed accessibility text cut-off
- Fixed carousel distribution height on iOS 18

## [4.5.1] - 2024-08-23

### Fixed

- Fixed bottomsheet bottom-edge background color
- Fixed system font accessibility sizing

## [4.5.0] - 2024-08-09

### Added

- Support for dynamic-height bottomsheet

## [4.4.0] - 2024-07-03

### Added

- Support collapsing the embedded layout with the close button

### Fixed

- Fix color mode changes on the RichText component after progression
- Fix Arabic/Farsi localized numbers in event dates

## [4.3.1] - 2024-05-23

### Fixed

- Fix Flutter embedded placement not tappable on second offer
- Add extra is-Rokt URL parameters under feature flag
- Bounding box rendering under feature flag
- Fix retry logic on nil-response in networking layer

## [4.3.0] - 2024-04-23

### Fixed

- Fix empty Flutter embedded placement height
- Fix RoktWebview menu on iPadOS
- Align StaticImage dark-URL behavior with Android
- Align overlay vertical-alignment key with Android and Web

## [4.2.0] - 2024-03-13

### Added

- Privacy Manifest support

### Fixed

- Fix overlay alignment

## [4.1.0] - 2024-02-26

### Fixed

- Re-register fonts and log on font errors
- Fix dark-mode switch on iOS 17
- Fix crash on text progress indicator
- Fix creative title rendering twice
- Fix crash on negative response
- Fix threading crash in BaseDependencyInjection sharedItems
- Open linked URLs from bottomsheet in full-screen height

[unreleased]: https://github.com/ROKT/rokt-sdk-ios/compare/5.8.0...HEAD
[5.8.0]: https://github.com/ROKT/rokt-sdk-ios/compare/5.7.0...5.8.0
[5.7.0]: https://github.com/ROKT/rokt-sdk-ios/compare/5.6.3...5.7.0
[5.6.3]: https://github.com/ROKT/rokt-sdk-ios/compare/5.6.1...5.6.3
[5.6.2]: https://github.com/ROKT/rokt-sdk-ios/compare/5.6.1...5.6.2
[5.6.1]: https://github.com/ROKT/rokt-sdk-ios/compare/5.6.0...5.6.1
[5.6.0]: https://github.com/ROKT/rokt-sdk-ios/compare/5.5.6...5.6.0
[5.5.6]: https://github.com/ROKT/rokt-sdk-ios/compare/5.5.5...5.5.6
[5.5.5]: https://github.com/ROKT/rokt-sdk-ios/compare/5.5.4...5.5.5
[5.5.4]: https://github.com/ROKT/rokt-sdk-ios/compare/5.5.3...5.5.4
[5.5.3]: https://github.com/ROKT/rokt-sdk-ios/compare/5.5.2...5.5.3
[5.5.2]: https://github.com/ROKT/rokt-sdk-ios/compare/5.5.1...5.5.2
[5.5.1]: https://github.com/ROKT/rokt-sdk-ios/compare/5.5.0...5.5.1
[5.5.0]: https://github.com/ROKT/rokt-sdk-ios/compare/5.4.1...5.5.0
[5.4.1]: https://github.com/ROKT/rokt-sdk-ios/compare/5.4.0...5.4.1
[5.4.0]: https://github.com/ROKT/rokt-sdk-ios/compare/5.3.4...5.4.0
[5.3.4]: https://github.com/ROKT/rokt-sdk-ios/compare/5.3.3...5.3.4
[5.3.3]: https://github.com/ROKT/rokt-sdk-ios/compare/5.3.2...5.3.3
[5.3.2]: https://github.com/ROKT/rokt-sdk-ios/compare/5.3.1...5.3.2
[5.3.1]: https://github.com/ROKT/rokt-sdk-ios/compare/5.3.0...5.3.1
[5.3.0]: https://github.com/ROKT/rokt-sdk-ios/compare/5.2.6...5.3.0
[5.2.6]: https://github.com/ROKT/rokt-sdk-ios/compare/5.2.5...5.2.6
[5.2.5]: https://github.com/ROKT/rokt-sdk-ios/compare/5.2.4...5.2.5
[5.2.4]: https://github.com/ROKT/rokt-sdk-ios/compare/5.2.3...5.2.4
[5.2.3]: https://github.com/ROKT/rokt-sdk-ios/compare/5.2.2...5.2.3
[5.2.2]: https://github.com/ROKT/rokt-sdk-ios/compare/5.2.1...5.2.2
[5.2.1]: https://github.com/ROKT/rokt-sdk-ios/compare/5.2.0...5.2.1
[5.2.0]: https://github.com/ROKT/rokt-sdk-ios/compare/5.1.0...5.2.0
[5.1.0]: https://github.com/ROKT/rokt-sdk-ios/compare/5.0.0...5.1.0
[5.0.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.16.4...5.0.0
[4.16.4]: https://github.com/ROKT/rokt-sdk-ios/compare/4.16.3...4.16.4
[4.16.3]: https://github.com/ROKT/rokt-sdk-ios/compare/4.16.2...4.16.3
[4.16.2]: https://github.com/ROKT/rokt-sdk-ios/compare/4.16.1...4.16.2
[4.16.1]: https://github.com/ROKT/rokt-sdk-ios/compare/4.16.0...4.16.1
[4.16.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.15.0...4.16.0
[4.15.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.14.6...4.15.0
[4.14.6]: https://github.com/ROKT/rokt-sdk-ios/compare/4.14.5...4.14.6
[4.14.5]: https://github.com/ROKT/rokt-sdk-ios/compare/4.14.4...4.14.5
[4.14.4]: https://github.com/ROKT/rokt-sdk-ios/compare/4.14.3...4.14.4
[4.14.3]: https://github.com/ROKT/rokt-sdk-ios/compare/4.14.2...4.14.3
[4.14.2]: https://github.com/ROKT/rokt-sdk-ios/compare/4.14.1...4.14.2
[4.14.1]: https://github.com/ROKT/rokt-sdk-ios/compare/4.14.0...4.14.1
[4.14.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.13.0...4.14.0
[4.13.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.12.1...4.13.0
[4.12.1]: https://github.com/ROKT/rokt-sdk-ios/compare/4.12.0...4.12.1
[4.12.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.11.0...4.12.0
[4.11.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.10.0...4.11.0
[4.10.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.9.1...4.10.0
[4.9.1]: https://github.com/ROKT/rokt-sdk-ios/compare/4.9.0...4.9.1
[4.9.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.8.1...4.9.0
[4.8.1]: https://github.com/ROKT/rokt-sdk-ios/compare/4.8.0...4.8.1
[4.8.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.7.0...4.8.0
[4.7.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.6.1...4.7.0
[4.6.1]: https://github.com/ROKT/rokt-sdk-ios/compare/4.6.0...4.6.1
[4.6.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.5.1...4.6.0
[4.5.1]: https://github.com/ROKT/rokt-sdk-ios/compare/4.5.0...4.5.1
[4.5.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.4.0...4.5.0
[4.4.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.3.1...4.4.0
[4.3.1]: https://github.com/ROKT/rokt-sdk-ios/compare/4.3.0...4.3.1
[4.3.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.2.0...4.3.0
[4.2.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.1.0...4.2.0
[4.1.0]: https://github.com/ROKT/rokt-sdk-ios/compare/4.0.11-beta.9...4.1.0
