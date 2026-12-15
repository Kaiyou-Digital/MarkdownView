# AGENTS.md — MarkdownView

A native markdown renderer (AppKit/UIKit text views behind a SwiftUI wrapper).
It is consumed as a **released SPM version** through `remarka-view`
(`Kaiyou-Digital/remarka-view`, which pins this package with `exact:`), which in
turn is used by Remarka and Curator. A fix for those apps is: land here, tag,
bump the pin in remarka-view's `Package.swift` and tag it, then bump
`exactVersion` for `RemarkaView` in each app's `project.yml`. Remarka and Curator
should stay on the same RemarkaView version.

## Verify

- Run `Script/lint.sh`, `swift test`, and `Script/test.sh` (covers all shipping Apple platforms, Mac Catalyst test compilation, and watchOS).
- Back any performance claim with before/after `op_ms` output from `MarkdownViewBenchmark`, naming which case moved.

## Design judgment calls

- **Streaming is the hot path.** Keep per-token rebuild work proportional to what changed rather than whole-document size, and avoid introducing extra layout passes or state feedback loops.
- **Native readability over strict CommonMark edge cases.** Keep typography, layout, and appearance consistent across AppKit and UIKit/Mac Catalyst rather than chasing spec corners at the expense of rendering quality.
- **Prefer concrete types.** Avoid protocol-oriented abstractions unless a real extension seam requires one.
