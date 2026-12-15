# Local ShellCheck option A measurement

The 2026-09-05 lint-cost audit measured the seven roots from the missed-reply incident at commit `f09de8a3d3a550b13b4d535346fbc7b9ac0d6c19`: `bin/fm-brief.sh`, `tests/fm-brief.test.sh`, `tests/fm-classify-corr-token.test.sh`, and four status-routing roots since removed from the repository.

ShellCheck was the repository-pinned 0.11.0 Darwin arm64 build.
The baseline was one source-aware invocation containing all seven roots.
Option A used one process per root, omitted `--external-sources`, retained extended dataflow, and applied the local cross-file exclusion list.
Both variants were measured in the same quiet-host window:

| Variant | User + system CPU | Reduction | Worst-process RSS | Reduction |
| --- | ---: | ---: | ---: | ---: |
| source-aware baseline | 140.1 s | n/a | 8.30 GB | n/a |
| option A, per-root processes | 9.8 s | 93.0% | 0.56 GB | 93.3% |

## Reproduction

Use the root list and commands in `docs/verification/lint-option-a.md` at commit `87b4e5aca7d731fce00e3d3f3e14acf1afc27a30` to run the measurement against the measured revision above.

CPU and RSS vary with host load, so percentage claims must compare runs from one measurement window.
When results must be compared across windows, use the reported `bytes_allocated` totals as the stable work proxy rather than quoting a CPU or RSS ratio.
