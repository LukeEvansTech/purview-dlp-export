# Changelog

All notable changes to this project are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.2.2] - 2026-12-27

### Fixed

- A rule's reference to a deleted SIT or sensitivity label now carries `"Orphan": true` in the JSON body. Exports previously wrote `"Orphan": false`, although the overview, detail and CSV outputs already showed the reference as `<orphan id=...>`.
- The three rendered outputs now read the `Orphan` flag, so a deleted reference that still carries an old name in the rule also renders as `<orphan id=...>`.

The JSON body changes once, from `"Orphan": false` to `"Orphan": true`, for rules that reference a deleted SIT or label. That difference does not mean the rule changed in the tenant. Other rules are unaffected, and re-runs are stable thereafter.

## [0.2.1] - 2026-12-26

### Fixed

- The export no longer crashes on rules whose conditions sit inside nested groups.
- SITs and sensitivity labels inside nested condition groups, at any depth, now appear in the overview, detail and CSV outputs, in each rule's resolved references in the JSON body, and, when they have an ID, in `ReferencedSits`/`ReferencedLabels`. A rule with only nested detectors previously read `(no conditions)`.
- SITs held in a condition's `Groups` as `Sensitivetypes` are now read; only `Labels` were before. Trainable classifiers, which can have a name and no ID, keep the name stored in the rule.
- A detector inside a NOT group is shown as `NOT <name>` and carries `"Negated": true` in the JSON body.
- A SIT used more than once in a rule now shows each occurrence's own confidence and instance count instead of the last one's, and `Detects` lists each distinct entry once (`X` and `NOT X` are distinct).

The JSON body changes once for rules that use these shapes; re-runs are stable thereafter.

## [0.2.0] - 2026-06-10

### Added

- Unattached rules are surfaced instead of silently dropped: rules whose `ParentPolicyName` matches no exported policy land in the view's `UnattachedRules` collection and render as a warning line in the overview, a dedicated detail section, and `<unattached: name>` rows in the CSV matrix.
- `Compress-EnumCollision` now fails loudly, naming the offending JSON fragment, when an enum-collision pair escapes the flatten patterns (previously an obscure `ConvertFrom-Json` duplicated-keys crash on Windows PowerShell 5.1).
- `tests/Inventory.Tests.ps1` - covers `Get-DlpInventory` against mocked Purview cmdlets (bulk fetch, name resolution, orphan handling, failure propagation).
- Windows PowerShell 5.1 support: replaced `ConvertFrom-Json -AsHashtable` (PS 6+ only) with a 5.1-safe ordered-tree deep-sort helper. Version gate and manifest floor lowered to 5.1. PSScriptAnalyzer compatibility rules added as a static safety net.
- `ConvertTo-DlpView` in `src/PurviewDlpRender.psm1` - pure view-model builder that resolves workload tokens, mode strings, and advanced-rule confidence/instance-counts into a single presentation model shared by all three emitters.
- `Export-DlpOverviewMarkdown` - writes `baseline-YYYYMMDD-<tenant>-overview.md`: a header with policy/rule counts and one Markdown table row per policy.
- `Export-DlpDetailMarkdown` - writes `baseline-YYYYMMDD-<tenant>-detail.md`: a full per-policy/per-rule narrative with conditions, actions, and exceptions in plain English.
- `Export-DlpMatrixCsv` - writes `baseline-YYYYMMDD-<tenant>-matrix.csv`: one row per rule, RFC-4180 quoted, for sorting and filtering in Excel.
- Entrypoint now imports `PurviewDlpRender.psm1`, builds the view model once, and writes all five output files (`.json`, `.meta.json`, `-overview.md`, `-detail.md`, `-matrix.csv`).

### Changed

- `Get-DlpInventory` resolves referenced SIT/label names by bulk-fetching each catalogue once instead of one remote call per ID. A catalogue fetch failure now aborts the run; previously a transient failure was silently recorded as an orphan, changing the baseline bytes.
- `ReferencedSits`/`ReferencedLabels` sort by `Name, Id` so null-named orphan references order deterministically across runs.
- The JSON body and meta sidecar are written with LF line endings on every OS, matching the three rendered outputs. On Windows this changes the baseline once (CRLF to LF); re-runs are stable thereafter.
- The output filename date stamp is pinned to the invariant culture so locale calendars (e.g. Buddhist era) cannot change filenames.

### Fixed

- `Expand-AdvancedRuleReference` no longer throws under StrictMode on heterogeneous `AdvancedRule` shapes (flat items with no ID, Groups labels missing `Name`/`Type`); references without an ID are skipped.
- `Format-InstanceCount` no longer fabricates `0-N instances` / `N-0 instances` from empty-string min/max values.

### Removed

- `Export-DlpBaselineMarkdown` and its private helpers `Format-RuleCondition` / `Format-RuleAction` - superseded by the three layered emitters above.

## [0.1.0] - 2026-05-22

Initial release.

### Added

- `Connect-PurviewDlpSession` - interactive auth wrapper around `Connect-IPPSSession`.
- `Get-DlpInventory` - reads policies, rules, and resolves referenced SIT/label names. Parses `AdvancedRule` JSON for the canonical condition representation.
- `ConvertTo-NormalisedBaseline` - pure normalisation: strips volatile fields, sorts keys deeply, backfills SIT/label names from `AdvancedRule`, annotates orphan references, flattens Purview enum-collision pairs to byte-stable JSON.
- `Export-DlpBaselineJson` - writes the JSON body plus a `.meta.json` audit sidecar (UTF-8, no BOM).
- `Export-DlpBaselineMarkdown` - writes a per-policy/per-rule narrative Markdown summary with LF line endings.
- Entrypoint script `scripts/Export-PurviewDlp.ps1` with PowerShell version + module pre-flight checks and fail-closed error handling.
- 47 Pester tests covering the pure pipeline against synthetic and realistic-shape fixtures.
- CI: Pester matrix across `ubuntu-latest`, `macos-latest`, `windows-latest`; super-linter via `LukeEvansTech/shared-workflows`.

[Unreleased]: https://github.com/LukeEvansTech/purview-dlp-export/compare/v0.2.2...HEAD
[0.2.2]: https://github.com/LukeEvansTech/purview-dlp-export/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/LukeEvansTech/purview-dlp-export/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/LukeEvansTech/purview-dlp-export/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/LukeEvansTech/purview-dlp-export/releases/tag/v0.1.0
