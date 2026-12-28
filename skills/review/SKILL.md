---
name: review
description: >-
  Review Stream Video Swift changes or check PR comments against source.
  Use for local diffs, pull requests, and checks before a code PR handoff.
---

# Review

Apply [shared rules](../../AGENTS.md). Review alone does not authorize fixes.

## Workflow

1. Record the scope, candidate revision, and actual base revision.
   Include working changes for local review. Read the current base and head for a PR.
2. List every changed file. Read each diff with its callers and tests.
   Include new files, deleted files, resources, and project membership.
   Record skipped files with reasons. Distinguish existing defects from
   regressions introduced by the candidate.
3. Check behavior, API compatibility, ownership, concurrency, and cleanup.
   Follow stale completion, cancellation, reconnect, and teardown paths
   where affected. Prefer the smallest complete fix over added abstractions.
   Check review comments independently against the current source.
   Check affected contracts against [related repositories](../../AGENTS.md#related-repositories).
   Check the [comment rules](../../AGENTS.md#comments), [test design](../test/SKILL.md#test-design),
   [repeated-run evidence](../test/SKILL.md#test-reliability), and [binary size](../development/SKILL.md#binary-size).
   For WebRTC changes, check the [integration rules](../development/references/webrtc.md).
   For public interface changes, follow the [documentation decision](../development/SKILL.md#public-interface-documentation).
   Check [changelog rules](../development/SKILL.md#changelog) for qualifying changes and every edited entry.
   Run the [antislop review pass](../development/references/antislop.md#review-pass).
   Cite the rule id for each violation.
   Report missing updates or validation.
4. Run each requested review workflow when available.
   Use a separate reviewer for an independent pass when available.
   Report unavailable workflows and manual coverage accurately.
   A file-selection command alone does not complete a review.
5. Report actionable findings by severity with file and line references.
   Explain the trigger, impact, and correction. Include coverage and
   validation limits. If none remain, say so without implying runtime proof.

## Open Code Review

For code reviews, use host-agent delegation when `ocr` is available.
Use OCR-managed model execution only when explicitly requested and configured.
For local changes, run `ocr delegate preview --format json`.
For a PR, add `--from <actual-base-ref> --to <candidate-sha>`.
Resolve those placeholders before execution.

Fetch rules with `ocr delegate rule --format json <paths...>`.
Read the selected files and apply the rules yourself.
Manually cover exclusions, including tests and test plans.
If OCR is unavailable, disclose the limit and complete the manual review.
Delegation requires no separate model provider.

## Automated review comments

Review bots also comment on pull requests. Check each finding against the current source before you act on it.
With authorization to reply, answer each thread once:

- For a valid finding, fix it and name the commit that contains the fix.
- For a declined finding, give the reason in one or two sentences.

These reasons are accepted for declining a finding. State the applicable one:

- The code is in the demo app only, and the finding has no effect on the SDK.
- The behavior is intentional and agrees with another SDK or with the backend contract.
- The finding is about style only, and the formatter accepts the code.
- The fix needs a seam in production code that only a test uses.
- The scenario cannot occur. Name the caller or the invariant that prevents it.

Do not rename tests or add abstractions only to satisfy a bot.

## Handoff

### Explain the diff

Reviewers most often ask why a change is necessary. Answer before they ask.
In the chat handoff, list each hunk that a reader cannot understand from the diff alone, with its reason:

- Removed code, and the code that replaces it.
- Code that moved without a change.
- A changed order of operations, queue, or priority.
- A hardcoded value or a new default.
- A change that is not related to the goal.
- Generated files, and the command that generated them.

With authorization, post these notes as review comments on the pull request.

### Merge readiness

An approval does not make a pull request ready to merge.
Before you report it as ready, read the remote check results for the head commit. Report each failing check.
For changes to audio, joining, reconnection, CallKit, or media, the team tests the branch on real calls before merge.
List the scenarios to test in Manual Testing Notes. Report them as not tested until a person confirms them.

### PR titles

Start the title with a type tag, then a space, then an imperative summary of the user-visible result.
Use `[Fix]`, `[Enhancement]`, `[Feature]`, `[CI]`, `[Docs]`, or `[Hygiene]`.
Example: `[Fix] Keep local audio muted when signaling fails`.
Put ticket identifiers in Issue Links, not in the title.

### PR descriptions

`Dangerfile` checks every pull request that is not a draft. It warns in these conditions:

- A checklist line marked `(required)` is not ticked.
- The diff has more than 500 lines. Split the work, or stack pull requests on a feature branch.
- The manual QA box is ticked and the pull request has no `QAed` label.

Tick the manual QA box only when the change needs manual QA. Report each required box that you cannot tick truthfully.

For every PR description you create or edit, read the current [GitHub template](../../.github/PULL_REQUEST_TEMPLATE.md).
Preserve its headings, order, required sections, and checklist wording. Keep checklist states truthful.
Keep the description focused on the problem, fix, and manual testing steps:

- Use Goal for the problem and its user impact.
- Use Summary for the fix and resulting behavior.
- Use Implementation only for technical details needed to understand the fix or a relevant design decision.
  Exclude implementation-process details, such as work chronology, TDD steps, agent activity, and review workflow.
- Use Manual Testing Notes for prerequisites, numbered actions, and expected results.
  Describe steps a reviewer can follow. Do not imply that unperformed manual testing passed.
  If manual testing does not apply, state that briefly.
- Include relevant issue links and visual evidence in their template sections.

Exclude local validation reports: build commands, test counts, pass/fail logs, toolchain details, and local environment failures.
Report validation evidence and pending checks in the chat handoff, separate from the PR description.
Before publication or update, compare the complete description with the current template and these content rules.
Keep the PR draft while required checks or acceptance remain pending.
