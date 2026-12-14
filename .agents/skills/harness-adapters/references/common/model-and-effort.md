# Model and effort

Load this with the selected tool reference before choosing, validating, or changing either axis.
Add `references/common/dispatch.md` for configured profile precedence.

## Axes and precedence

`../../../bin/fm-spawn.sh` accepts concrete `--harness`, `--model`, and `--effort` values selected at intake; scripts never parse natural-language dispatch rules.
The tool reference records verified flags, accepted values, omission behavior, and discovery.

Effort precedence is a per-task captain instruction, then applicable dispatch profile, then the fallback below.
Never replace either higher-precedence value.
Use the fallback only when neither specifies effort.

Use `low` for well-understood work with an explicit bounded path and `xhigh` for ambiguous investigation or design.
Choose intermediate levels as complexity, uncertainty, blast radius, or open-ended reasoning rises.
If an adapter lacks `xhigh`, cap at its highest supported non-`max` level rather than silently omitting the intent.
Never select `max` through this fallback; only an explicit per-task or standing captain preference permits it.

The explicit native `ultra` value follows the model-scoped refusal contract in `../../../bin/fm-harness.sh validate-native-effort`; it is never silently omitted or mapped to a Pi level.
For other values, if requested effort is outside the adapter's accepted set, the spawn records `effort=` in task metadata but emits no effort flag.
This preserves launch success instead of passing a known-bad value, with an explicit omission warning.
A harness with no verified interactive effort flag follows the same record-and-omit contract.

## Harness and provider identity

Harness identity is independent of model provider.
`harness=pi` with `model=anthropic/claude-*` is Pi using Anthropic, not standalone Claude Code, and does not require Claude CLI login.
`harness=omp` with `model=openai-codex/*` is omp routing an OpenAI Codex model, not `harness=codex`.

No script resolves credential provenance for you.
Establish it from the tool's discovery surface and `quota-axi auth --json --no-credential-refresh` per-provider sources, and show the reasoning rather than inferring it from a name.

## Discovery

Treat model and provider knowledge as current discovery, not a permanent namespace or mapping.
Use the selected tool reference's authoritative surface in the current authenticated environment because availability changes by version, account, and configuration.

For an unfamiliar namespace, establish support and provider identity from that harness's CLI help, model listing, or current documentation.
An account-reaching listing that omits a model is concrete unsupported evidence; block the candidate and quote it.
An unreachable surface establishes nothing; report uncertainty instead of a verdict.

For a matched profile array, return to `quota-array-dispatch` only after establishing every candidate's harness support, provider relationship, and uncertainty.

## Launch and runtime evidence

`../../../bin/fm-spawn.sh` owns requested-setting metadata, emitted-control evidence and generation-bound Pi runtime observations.
Read its `launch-profile` result before reporting a profile as applied, and treat `effective_profile=unverified` as uncertainty requiring runtime evidence.
Model access, billing, actual provider service tier and later in-session changes cannot be proved from launch flags.
Reasoning effort and service speed are independent axes; a model name containing "flash" does not establish priority service.
