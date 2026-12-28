# Antislop rules

Slop is code or text that works but that a maintainer of this repository would not write.
It adds surface, duplicates an existing mechanism, or hides the intent.
Use this reference when you write a change and when you review one.

Rule ids are stable. Cite them in review findings. A removed rule leaves a gap.
A rule yields only to an explicit user instruction or to a pattern the surrounding file already requires.

## Before you write

Answer these questions from the source. Do not answer them from memory.

1. Which symptom does the task name, and which code path produces it?
2. Which type owns that behavior today?
3. Which existing helper, pattern, or pipeline already does part of the work?
4. What is the smallest diff that fixes the cause for every caller?

## Scope

- **S1** Fix the reported cause. After the change, read the report again and confirm that the diff removes it.
  Revert earlier attempts that do not contribute to the fix.
- **S2** Reproduce the defect with a test that fails before the fix and passes after it.
  Follow the [TDD gate](../SKILL.md#tdd-gate).
- **S3** Do not add handling for conditions that no report, contract, or test shows.
  Record a rare case as a follow-up instead.
- **S4** Keep unrelated work out of the diff. Do not reformat, rename, or delete nearby code.
  Do not edit generated code by hand. Explain every removal.
- **S5** Put new behavior in the component that owns it.
  Do not add feature state or reporting to `Call`, `CallState`, or another shared type for convenience.
  Keep one owner for each value and inject that owner where it is needed.
- **S6** Keep existing behavior for existing integrators. Add an opt-in for new behavior:
  a new enum case, a parameter with a safe default, or a view modifier.
  Do not change the meaning of an existing value.
- **S7** Move a separate concern to its own ticket or pull request.
  Do not attach it to an unrelated change.
- **S8** Do not hardcode a value that the backend, the caller, or the configuration decides.
  Inject it.
- **S9** Do not add a fallback, a retry, a platform branch, or a dependency that the task does not require.
  Retry only failures that can recover.
- **S10** Do not hide an error behind `nil`, `false`, an empty result, or `try?`.
  Report it with a value that a reader can understand.
  Do not add a defensive check on a path that the owner already guarantees.

## Reuse

- **R1** Search this repository and Swift Core for an existing mechanism before you add one.
  Extend the existing mechanism. Do not write a second one next to it.
- **R2** Use the repository components for these jobs:

  | Job | Use | Do not use |
  | --- | --- | --- |
  | Async work from a Combine pipeline | `sinkTask` | `Task` started in `sink` |
  | Task lifetime in SDK code | `Task(disposableBag:)` | A bare `Task { }` that nothing can cancel |
  | Main-actor work | `Task(disposableBag:) { @MainActor in }` | `DispatchQueue.main.async` |
  | Timers | `DefaultTimer` | `Foundation.Timer` |
  | Shared dependencies | `InjectedValues` and `@Injected` | A singleton or a static instance |
  | Serialized state changes | A serial `processingQueue` or `Store<Namespace>` | `NSLock`, an atomic wrapper |
  | Coding keys for hand-written models | The repository coding-key pattern | Ad hoc string keys |
  | Coordinator API calls | Generated `DefaultAPI` methods | A direct `makeRequest` call |
  | Owned observable objects in views | `StateObject` or `BackportStateObject` | `ObservedObject` |

- **R3** Give a new feature the shape of its nearest sibling.
  Copy the split of responsibilities, the type names, and the file layout.
- **R4** Define a rule or a type one time, near the code that uses it. Do not duplicate it for each caller.
- **R5** Compare shared behavior with the JavaScript SDK first, then with the Android SDK.
  State each intentional difference.
- **R6** Do not add a protocol with one implementation, a wrapper around an existing helper,
  or a second type with the same fields. Add the layer when a second real caller needs it.

## Types and API

- **T1** Put one type in each file. A protocol, a class, and an enum are separate types.
  A nested type stays in the file of its parent.
- **T2** Make every new type a `final class`. Use a `struct` only when a `struct` is required,
  for example a SwiftUI `View`. Classes produce a smaller binary in this SDK.
- **T3** Make properties `private let` by default. Widen access or mutability only for a real caller.
- **T4** Let tests replace dependencies through one internal initializer.
  Do not use a `var` override or a subclass for that purpose.
- **T5** Put each initializer in the file of its type. Do not spread an internal type across extensions.
- **T6** Do not use `@_spi`. Do not add a free function or a static method.
  Keep a static member that a protocol or an existing pattern requires, such as
  `InjectionKey.currentValue` or `==` of `Equatable`.
- **T7** Keep new API internal. Make a symbol `public` only when an integrator needs it.
  A demo app or a test is not a reason.
- **T8** Design the public surface for the shortest integration. Hide the components behind it.
- **T9** Model a concept as a type with computed properties.
  Do not add a helper type that classifies another type from outside.
  Keep value-like types immutable.
- **T10** Split a type that grows large into components, or move its state to a store.
  Prefer composition to one type that does everything.
- **T11** Do not force-cast, force-unwrap, or use `try!`. Use an optional and handle the missing case.
- **T12** Check the current Apple documentation for the API contract and use the documented form.

## Concurrency

- **C1** Do not mark a type `@MainActor` unless the whole type must stay on the main actor.
  Mark the member, or read main-actor state with `await` at the use site.
- **C2** Do not use `@unchecked Sendable` when `nonisolated`, a real `Sendable` type, or isolation removes the need.
- **C3** Do not use `DispatchQueue.main.async`.
  Use `Task(disposableBag: disposableBag) { @MainActor in ... }`.
- **C4** Send ordered work through one serial owner. Do not start one unstructured task for each event.
- **C5** Subscribe again when the observed instance can be replaced, for example the SFU adapter after a reconnect.
  A subscription to the old instance is stale.
- **C6** Do not read a copied value type and expect later updates. Read the owner.
- **C7** Do not add a Boolean flag for a fact that existing state already holds.
- **C8** Remove duplicates at the source of the values. Do not add a defensive check in each consumer.
- **C9** Handle cancellation, teardown, and stale completions for every asynchronous state change.
  Resume each continuation exactly one time.
- **C10** Do not deactivate or reconfigure `AVAudioSession` outside its owner.
  Do not activate it when CallKit owns activation.

## Combine and SwiftUI

- **U1** Write one `observeX()` method for each subscription. Its `sink` calls one `didX(...)` method.
  Keep closures to one line where possible.
- **U2** Use the operator that states the intent, for example `compactMap` to remove `nil` values.
- **U3** Call a named method from a view callback: `.onChange(of: value) { update($0) }`.
- **U4** Expose optional view behavior as a modifier, not as an initializer parameter.
- **U5** Name a new view after its existing counterpart.
  Hide the `UIViewRepresentable` type inside that view.
- **U6** Capture `self` weakly in long-lived subscriptions and tasks.

## Names and comments

- **N1** Follow the [Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/).
  Read the name at the call site. A reader must know what it does without the declaration.
- **N2** Use an imperative verb for a method with side effects. Make a Boolean read as an assertion.
  Name a parameter for its role. Avoid colloquial names such as `giveUp`.
- **N3** Use one name for one concept in code, tests, documentation, and the changelog.
- **N4** Document declarations with DocC (`///`) only.
  Do not put a `//` comment above a declaration. Do not mix `//` and `///` on one declaration.
- **N5** Explain a reason or a constraint. Delete a comment that repeats the code.
- **N6** Do not leave tool markers, agent notes, review history, or work chronology in comments.
- **N7** Do not label an API as beta in code, DocC, or documentation.
- **N8** Do not disable a lint rule to keep unsafe code. Change the code.

## Tests

- **X1** State what each test proves. Delete a test that cannot fail for the defect it names.
- **X2** Know the exact number of expected effects and assert it.
  Do not make an assertion tolerant to hide nondeterminism.
- **X3** Do not wait for elapsed time. Wait for a signal that only the expected effect produces.
- **X4** Do not add a production seam, flag, or access level only for a test.
- **X5** Find the cause of a test that starts to fail. Do not retry it and do not weaken it.

## Changelog, documentation, and review text

- **D1** Write one short changelog entry for each user-visible change.
  Omit generated models, internal types, and technical detail.
  A stacked feature gets one entry at the top of the stack.
- **D2** Document only public API. Describe what the integrator does, not how the SDK works inside.
- **D3** Keep code examples minimal. Omit surrounding code that the reader can infer.
- **D4** Keep each pull request description equal to its current diff.
- **D5** Do not add AI or tool attribution to commits, pull requests, comments, or documentation.
- **D6** Write plain text for human readers:
  - Use the plain word and the active voice. Put one idea in each sentence.
  - Name the mechanism or the number. Delete a sentence that fits any project.
  - Delete filler, praise, hedges, and closing summaries.
  - Do not use decorative emphasis, emojis, or dashes as sentence connectors.

## Review pass

Apply this pass after the [review workflow](../../review/SKILL.md#workflow) checks correctness.
Run it as a separate pass over the finished diff. Preserve behavior. Do not redesign during the pass.
The pass does not replace tests or source verification.

1. For each added type, function, flag, parameter, and file, ask: is it needed, and does the repository already have it?
2. For each changed line, ask: does it serve the reported cause? Report lines that do not (S4).
3. Check each new Swift file against T, C, U, and N rules. Check each test against X rules.
4. Check the changelog, documentation, and description against D rules.
5. Report each violation with its rule id, file, and line. Propose the smaller alternative.
6. Do not report style that the surrounding file already uses and the change did not add.

When a review or a user correction finds the same pattern twice and no rule covers it, add a rule here.
Tighten or delete a rule that produces awkward results.
