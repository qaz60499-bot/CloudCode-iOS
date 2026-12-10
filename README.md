# Cloud Code iOS

## Import a desktop Provider configuration

`scripts/export_provider_config.py` exports explicitly selected providers from the existing
CloudRuntime registry. Version 2 includes the HTTPS Base URL, authentication, protocol,
and separate model/protocol scopes for each Key. Synced providers use stable
`imported-<desktop-provider-id>` identifiers so they do not replace bundled providers.

```powershell
& 'D:\Python314\python.exe' -B scripts/export_provider_config.py --provider PROVIDER_ID --dry-run
& 'D:\Python314\python.exe' -B scripts/export_provider_config.py --provider PROVIDER_ID --output 'D:\CloudCodePrivate\provider-config.json'
```

Replace `PROVIDER_ID` with a selected registry ID; repeat `--provider` to include another.
Create the destination directory beforehand. Omitting `--output` only validates and prints
counts. File export refuses Git worktrees (including ignored directories), the runtime
directory, linked paths, existing files, unsupported or stale catalogs, and PC loopback
endpoints. Windows files are created with a private user/SYSTEM ACL. The JSON itself is
plaintext: transfer it only through a trusted private channel and remove the source copy
after import. It is never placed in an IPA or committed to Git by this exporter.

On iPhone, open Settings → Key management → **导入厂商配置（文件 / 粘贴）**.
Choose JSON or explicitly paste, review the destination and scopes, then confirm. Keys
go to device-only Keychain; ordinary configuration stores metadata and fingerprints.
All keys are read back before the metadata commit; a failed commit rolls back Keychain.
Imports wait until running tasks and Provider checks finish. A changed preview must be
read again. Import does not contact the upstream; use the existing Key check/model refresh
after selecting the imported provider. Successfully pasted content is cleared only if the
clipboard still contains that same configuration. Source files are retained for the user
to delete. Legacy v1 Key-only JSON is supported only for existing providers and slots;
unknown entries cause the entire preview to fail.

Local exporter regression: `D:\Python314\python.exe -B -m unittest discover -s scripts/tests -p test_export_provider_config.py`.
On macOS, run `swift test --filter ProviderConfigurationTransferTests`,
`swift test --filter IPAInstallSnapshotTests`, and `swift test --filter CurrentContainerResolutionTests`,
followed by the existing core suite and unsigned iOS build from `ios-ci.yml`.
Windows syntax checks do not prove Swift type correctness, signing, or device behavior.

Cloud Code iOS is an independent, on-device, Tool-first agent for iPhone. It is not a RemoteAI module and does not require the Windows RemoteAI Agent.

Phase 1 focuses on a native Agent Core, capability-aware phone intelligence, structured filesystem/app/IPA tools, transactional safety, resumable tasks, and a native SwiftUI activity console. TrollStore/high-privilege support is treated as a capability layer rather than an assumption.

## Core execution order

1. Structured native tool
2. CLI / filesystem / container semantic tool
3. Private-framework or privileged adapter
4. Validated URL Scheme adapter
5. GUI automation fallback

`advanced.shell` exists only as an explicitly high-risk escape hatch. The LLM is never given an unrestricted root-shell primitive.

## Phase 1 implemented surface

- Provider / Key / Model configuration with Keychain-backed provider key storage.
- OpenAI-compatible streaming chat + tool-call loop + retry.
- Session history, task checkpoints and interrupted-task discovery.
- Capability Probe with `available`, `unavailable`, `unknown`, and `device_validation_required` states.
- Resource Graph + progressive indexing.
- Logical `app://`, `container://`, `file://`, and `ipa://` resource resolution.
- Installed-app discovery through a runtime LaunchServices adapter when available; own-app-only fallback otherwise.
- Structured file list/search/read/create/modify/delete and storage analysis.
- App Knowledge Registry for learned app/tool routes.
- IPA locate/inspect/extract with archive traversal checks, Info.plist parsing, Mach-O architecture inspection, framework/extension/signature metadata.
- Safe/Balanced/Full policy modes.
- Cloud Code Trash with restore and separately controlled permanent deletion.
- Important-file transactions with diff, approval, backup, TOCTOU revalidation, atomic replacement, postcondition verification, audit and rollback.
- Untrusted tool-output envelope to keep file/web/IPA/app text as data rather than agent instructions.
- GUI automation protocol (`openApp`, tree, screenshot, tap, type, scroll, swipe, verify) with an unavailable backend by default until a real backend proves readiness.
- General cross-App phone tasks use the same capability-aware planner: current AX/OCR and bounded read-only local data/document tools are selected from the request, OCR exposes same-row element indices for field/value association, and App-specific aliases remain hints rather than required routes.
- ios_system dynamic adapter for `advanced.shell` only when the symbol is actually present.
- Swift Package unit tests and XcodeGen iOS project.
- GitHub Actions macOS workflow for package tests, simulator build, unsigned device build, IPA verification and artifact upload.

## Capability rule

`device_validation_required` is **not** permission to execute. A tool that requires such a capability remains blocked until a real device probe upgrades it to `available`.

This is intentional: the project does not use “try the privileged operation and infer permission from failure” as its capability model.

## High-privilege target

The device candidate uses the experimental TrollStore privileged entitlement profile and contains no Provider credentials. Import credentials explicitly after installation. The installed host must pass its own Keychain add/read/delete/absence probe; signature metadata alone does not prove authorization or resolve `errSecMissingEntitlement (-34018)`. A macOS build also does not prove root-helper behavior, cross-app container access, installation, termination or GUI control. These capabilities remain subject to device validation.

See:

- `docs/reference-research.md`
- `docs/device-validation.md`
- `Entitlements/TrollStore.entitlements` (experimental device candidate profile)
- `Entitlements/TrollStoreFallback.entitlements` (CI-only simulation of TrollStore's standard fallback identity/Keychain entitlements)

## Build

Core package on macOS:

```sh
swift test
```

iOS project:

```sh
xcodegen generate
xcodebuild -project CloudCodeIOS.xcodeproj -scheme CloudCodeIOS -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO build
```

The GitHub workflow also creates `build/CloudCode-iOS-unsigned.ipa` and verifies its archive structure before uploading it.

## Phone task entry

Cloud Code exposes Shortcuts actions to run a task, inspect running task IDs and request
stopping the current task by ID. They open the app and use its existing runtime, permission
policy and execution ledger. A run action requires an explicitly configured HTTPS provider;
it returns an accepted task ID, not a claim of successful completion. A busy runtime or
configuration transaction rejects a new task instead of steering the current task.

These actions do not invoke arbitrary third-party App Intents. Outbound URLs retain their
source validation, and foreground success still requires a fresh action-specific postcondition.
The optional PC bridge is a separate diagnostic adapter and is not required for this entry.
App Intent execution, independent phone control and inference with the computer disconnected
remain unverified until the new candidate passes the device plan in `docs/device-validation.md`.
