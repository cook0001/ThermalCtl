## Summary & Root Cause

Describe the problem being solved, the underlying root cause, and what this PR changes.

## Thermal Safety & Privilege Impact

List which subsystems and invariants this change touches (for example: 80-byte `SMCKeyData_t` C ABI, `SMCCodec` Intel/Apple Silicon codecs, emergency temperature override, `restoreFailsafe()` firmware handover on exit/sleep, `PeerAuth` `getpeereid` IPC gating, atomic `0644` config persistence, LaunchDaemon `root:wheel` permissions, or `linux-fan-control` protocol parity) and explain how those invariants remain intact.

## Verification

Check every command you ran locally and summarize the real output:

- [ ] `swift test`
- [ ] `swift build -c release --arch arm64 --arch x86_64`
- [ ] `bash -n scripts/*.sh`
- [ ] `plutil -lint scripts/com.cook0001.thermalctld.plist`
- [ ] `python3 .github/scripts/check_agent_policy.py --root .`
- [ ] `python3 -I -W error .github/scripts/test_check_agent_policy.py -v`

**Not verified locally:** (Explicitly state what could not be verified, such as physical Intel/Apple Silicon `AppleSMC` writes or live root `thermalctld` LaunchDaemon behavior.)

## AI Assistance Disclosure

State honestly whether an AI coding agent was used to draft, analyze, or modify any part of this PR. If yes, note which parts it assisted with and confirm that you reviewed and understand every changed line.

## Pre-Merge Checklist

- [ ] 80-byte `SMCKeyData_t` `_Static_assert`, `PeerAuth` IPC checks, emergency temperature clamp, and firmware handover remain intact.
- [ ] `AGENTS.md`, `CLAUDE.md`, `.github/copilot-instructions.md`, and `.github/CODEOWNERS` are intact.
- [ ] XCTests under `Tests/ThermalCtlCoreTests/` were added or updated for behavioral changes.
