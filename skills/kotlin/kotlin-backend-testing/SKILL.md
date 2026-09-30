---
name: kotlin-backend-testing
description: Use this skill whenever Kotlin backend code needs tests or has a test problem. That covers tests for new or changed code, a regression test for a bug, more coverage, a spec that fails, hangs or flakes, test setup for a new module, or a review of test code. It covers plain unit tests through @MicronautTest specs against real databases, with Kotest, MockK, Strikt and Testcontainers, including HTTP and WebSocket endpoints, coroutines, time and DB seeding. Load it at the start of any task that changes backend Kotlin behaviour (a new field, a fix, a refactor), since the change isn't done until its tests are. Use it even when the user doesn't say "test", e.g. "cover this bug", "prove this fix works" or "why is the proxy build red on DeviceServiceSpec", and even when they don't mention Kotlin, Micronaut or Kotest. Not for frontend (TypeScript/React) tests.
---

# Writing backend tests

`@MicronautTest` specs run the real application: it boots a full `ApplicationContext` for the spec, with databases and
caches running in Testcontainers. That buys high-fidelity tests, but only if you avoid a few non-obvious traps in how
micronaut-test and Kotest interact. The traps are listed under "Mocking" and "Setup hooks" below. They were verified
against the library versions below, not taken from the docs.

**Don't copy blindly from existing tests.** Many carry real bugs (tautological assertions, stubs that are silently
discarded, sleeps). Check any test you borrow from against this skill, and against the smells in section 10.

**Project-specific names and gotchas** (which base spec, which clock bean, known flaky specs) live in the project's
`AGENTS.md` (or `CLAUDE.md`) files, root and per module. Read them first; they override the generic names used here.

**References**, read when the task needs them:

| File                                  | Read when                                                                                                            |
|---------------------------------------|----------------------------------------------------------------------------------------------------------------------|
| `references/micronaut-test-kotest.md` | You need the `@MicronautTest`/`@MockBean` details behind section 3, or a config-variant context.                     |
| `references/setup-project-config.md`  | A module has no Kotest `ProjectConfig`, specs can't reach their Testcontainers, or it uses Micronaut Test Resources. |
| `references/setup-database-spec.md`   | A module has no DB base spec or seeding helper, or you're changing one.                                              |
| `references/setup-test-clock.md`      | Code reads the time and there's no clock bean, or a spec needs to control time.                                      |
| `references/setup-coroutine-scope.md` | Code launches background work and there's no app-wide scope, or a test can't wait for its work.                      |

Stack the rules were verified against: Kotest **6.1.11** (via `kotest-runner-junit5-jvm`), micronaut-test-kotest5
**5.1.1**, MockK **1.14.11**, Strikt **0.35.1**, Micronaut 5.1.x, KSP 2.3.12, JDK 25. Kotest 6 APIs apply:
`testCase.name.name` (not `.testName`), `io.kotest.engine.test.TestResult`, `override val extensions`.

`DatabaseDescribeSpec` and `TestSeeder` below stand for the project's DB base spec (wipes the tables before each test)
and its seeding helper. If the module has neither, set them up first (`references/setup-database-spec.md`).

**Spec style: `DescribeSpec` only.** Every new spec uses `DescribeSpec`: `describe`/`context` for groups and `it` for
tests. Specs that touch the database extend the DB base spec.
- Existing `FreeSpec`/`StringSpec` specs move to `DescribeSpec` when you next change them substantially. When you
  borrow from one, copy its structure and assertions, not its style.
- Why this style: the keyword always tells you whether a block is a group or a test. That matters because group bodies
  run once, outside any test (sections 3 and 4).
- Disable a test with `xit`/`xdescribe`, never by commenting it out.

## 1. Pick the lightest test that proves the behaviour

| What you're testing                                             | Spec shape                                                                                                                                              |
|-----------------------------------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------|
| Pure logic: parsers, mappers, schedulers' maths, validators     | Plain `DescribeSpec`, no `@MicronautTest`. Construct the class directly.                                                                                |
| A class with collaborators you'd rather not run                 | Plain `DescribeSpec`, construct it with `mockk()` collaborators.                                                                                        |
| Service or repository logic that touches the DB                 | `@MicronautTest` + the DB base spec, inject real beans, seed with the seeding helper.                                                                   |
| HTTP endpoint (status, auth, scoping, body)                     | As above, plus `@param:Client("/") httpClient: HttpClient` (and the project's test HTTP helpers, if any).                                               |
| Bean wiring under different config (`@Requires`, feature flags) | Plain `DescribeSpec` that starts its own context inside `use { }`: `ApplicationContext.builder().environments("test").properties(...).start().use { }`. |

Every `@MicronautTest` spec class boots its own application context. That costs seconds per class, so group related
cases in one spec rather than one class per case. Don't reach for `rebuildContext = true` or per-test `@Property` when a
builder-started context in a plain spec will do.

## 2. Spec skeleton (Micronaut + DB)

The types below are made up to show the shape.

```kotlin
@MicronautTest
class WidgetUpdateTest(
    @param:Client("/")
    private val httpClient: HttpClient,
    private val testSeeder: TestSeeder,
) : DatabaseDescribeSpec({

    describe("PUT /api/v1/widgets/{identifier}") {

        it("renames the widget and persists it") {
            val widget = testSeeder.createWidget(
                name = "Old Name",
            )

            val response = httpClient.toBlocking().exchange(
                HttpRequest.PUT(
                    "/api/v1/widgets/${widget.identifier}",
                    WidgetRequest.Update(
                        name = "New Name",
                    ),
                ),
                WidgetDTO::class.java,
            )

            expectThat(response) {
                get { this.status }.isEqualTo(HttpStatus.OK)
                get { this.body() }.isNotNull().get { this.name }.isEqualTo("New Name")
            }
            transaction {
                expectThat(WidgetDAO.findById(widget.id))
                    .isNotNull()
                    .get { this.name }
                    .isEqualTo("New Name")
            }
        }

        it("returns 404 for an unknown widget") {
            expectThrows<HttpClientResponseException> {
                httpClient.toBlocking().exchange(
                    HttpRequest.PUT(
                        "/api/v1/widgets/${UUID.randomUUID()}",
                        WidgetRequest.Update(
                            name = "New Name",
                        ),
                    ),
                    WidgetDTO::class.java,
                )
            }.get { this.status }.isEqualTo(HttpStatus.NOT_FOUND)
        }
    }
})
```

- Inject through the constructor. Use `@param:Client("/")` for the HTTP client (the `param:` target is required).
- Extend the DB base spec whenever the spec touches the database. It should wipe the tables before every `it`, and it
  can supply default `@MockBean`s shared by all DB specs (auth, for example).
- **If you add a table, add it to the base spec's wipe.** If the wipe turns FK checks off, `ON DELETE CASCADE` doesn't
  fire; list child tables explicitly.
- Stores the base spec doesn't wipe (Redis, for example) keep data between tests. Use unique identifiers
  (`UUID.randomUUID()`) and don't assert on global counts.
- Read a seeding helper before you count rows. Some create more than their name says (a parent that also creates
  children, or extra rows with random fields). Count on those rows explicitly, or seed with lower-level helpers.

## 3. Mocking with `@MockBean`

Mock only what you can't run: external HTTP clients, auth, event sinks you need to observe. The databases and caches
are real, so don't mock repositories or services that just wrap them. Don't `spyk` a real bean and hand-build the class
under test around it either; inject the real bean, or construct it with plain mocks in a plain spec.

This example uses made-up types to show the shape. The rules after it are the part that matters.

```kotlin
@MicronautTest
class CheckoutServiceTest(
    private val checkoutService: CheckoutService,
    private val paymentClient: PaymentClient,   // injected as a refreshable proxy, not the mock itself
) : DescribeSpec({

    it("charges the order") {
        val paymentClientMock = getMock(paymentClient) // resolve the mock OUTSIDE every/verify
        coEvery { paymentClientMock.charge(any(), any()) } returns ChargeResult.Accepted

        checkoutService.checkout(
            orderId = 1L,
            amountCents = 500,
        )

        coVerify(exactly = 1) {
            paymentClientMock.charge(
                orderId = 1L,
                amountCents = 500,
            )
        }
    }
}) {
    @MockBean(PaymentClient::class)
    fun paymentClient(): PaymentClient {
        return mockk()
    }
}
```

The rules below come from reading micronaut-test's source (`AbstractMicronautExtension.beforeEach`, `RefreshScope`)
and from scratch specs run against the versions above. Treat them as hard rules for those versions; after an upgrade,
see "Keeping this skill current".

1. **Micronaut throws away and recreates every `@MockBean` before *every* test case**, `describe`/`context` blocks
   included. Stubs and recorded calls never carry over from one test to the next. You don't need `clearMocks`, and
   `verify(exactly = n)` counts only the current test.
2. **Always resolve the mock first: `val xMock = getMock(x)`, then `every { xMock.foo() }`.** Never write
   `every { x.foo() }` or `every { getMock(x).foo() }`. If the mock is first created inside MockK's recording block,
   `RefreshScope` keys its lock under a `hashCode` answered mid-recording. The next test then dies in setup with
   `IllegalStateException: No lock present for object: X(#n)`. Relaxed mocks don't avoid it. A comment blaming
   "restubbing" for breaking the refresh is this bug.
3. **Per-test stubs go in the `it` body or in DSL `beforeTest { }`, never in `beforeEach` or a `describe`/`context`
   body.** Both the `beforeEach { }` DSL and `override fun beforeEach` run *before* Micronaut's refresh, so their stubs
   land on a mock that's discarded a moment later. A `describe` body's stubs are discarded when its `it` starts. With
   `relaxed = true` nothing fails; the code just gets default answers.
4. **Defaults shared by the whole spec go in the `@MockBean` factory**, e.g. `mockk { coEvery { ... } returns ... }`.
   The factory re-runs on every refresh, so those stubs are always present.
5. **Default to strict `mockk()`. Use `mockk(relaxUnitFun = true)` for fire-and-forget collaborators** (sinks,
   listeners, notifiers) whose functions return `Unit`. Anything that returns a value must still be stubbed, including a
   sink that returns the `Job` it launched (section 6). Avoid full
   `relaxed = true`: it turns a missing or discarded stub into a silent default (0, "", a relaxed object) and hides
   bugs like rule 3.
6. **Verify with concrete arguments and `exactly =`.** Use named-argument matchers where it helps readability. `any()`
   everywhere proves only that something was called, and `atLeast` "to allow for variations" proves less. Use
   `coEvery`/`coVerify` for suspend functions. Don't stub a mock with exact arguments and then verify those same
   arguments on it: that tests the mock, not the code.
7. A `@MockBean` method in a base spec applies to every subclass. Override it in the spec to change it for that spec
   only: make the base method `open`, and repeat the `@MockBean(...)` annotation on the override.
8. **Plain `DescribeSpec` specs (no `@MicronautTest`) get no refresh.** Mocks created once in the spec body keep stubs and
   calls across tests. Create them per test, or `clearMocks(...)` in `beforeTest`, which clears both by default.
9. Test-only beans declared in `src/test` are visible to **every** spec's context. Guard them with
   `@Requires(property = "spec.name", value = "MyTest")` and put `@Property(name = "spec.name", value = "MyTest")` on the
   spec.
10. **A spec that fails only in a full run is usually a victim, not the culprit.** When an `every`/`verify` block
    throws, MockK leaves its thread-local recorder mid-recording, and later specs on that thread fail with `No lock
    present for object` or `Failed matching mocking signature ... left matchers`. A `ResetMockKRecorder` listener in
    `ProjectConfig` contains it (`references/setup-project-config.md`). If you still see these errors, find the
    earlier test whose stubbing block threw: run the failing spec alone, then add the specs before it with `--tests`.
11. **`@MockBean` can't mock a `suspend` function that takes or returns a value class.** KSP leaves the `Continuation`
    out of the proxy override's mangled JVM name, so the override misses and calls silently reach the real bean.
    Non-suspend functions are fine. Replace the bean instead: a test `@Factory` whose `@Singleton @Replaces(X::class)`
    method returns `mockk()`, guarded as in rule 9 (or by its own property if several specs share it). It's the mock
    itself, not a proxy, so inject and stub it directly. It isn't refreshed: `clearMocks` and restub it in `beforeTest`.

## 4. Setup hooks and shared state

Kotest's default isolation is one spec instance for all its tests, so anything declared in the spec body is shared.

For an `it` in a `@MicronautTest` spec, the verified order is:

1. The spec's `beforeEach`: the DB base spec wipes the DB here.
2. Micronaut refreshes the `@MockBean`s.
3. The DSL `beforeTest` runs.
4. The test body runs.

- Seed data and stub mocks in `beforeTest { }` or in the `it` itself. `beforeTest` also fires for `describe`/`context`
  blocks, which is harmless but wasted work. Keep expensive setup out of it when a spec has deep nesting.
- `lateinit var` fixtures in the spec body are shared, so reassign them in `beforeTest`. Never compute results in a
  `describe` body: it runs once, outside any test, and a failure there is reported badly.
- The test clock is shared state too; see section 5.
- `@MicronautTest(transactional/rollback/transactionMode)` doesn't isolate anything when the data layer isn't
  Micronaut-managed (Exposed's `transaction { }`, for example), and Kotest setup isn't wrapped either. Isolation comes
  from the DB base spec's wipe.
- Don't enable Kotest's `TestExecutionMode.Concurrent` in DB specs: every leaf wipes the shared database.

## 5. Time: use the test clock

Code that reads the time should get it from an injected clock bean, never from `Instant.now()`, `LocalDate.now()` or
`Clock.systemUTC()`. Tests can then set the time instead of guessing it. Some production code still reads the wall
clock; when the code you're testing does, inject the clock as part of the change. Test helpers that default a timestamp
to `Instant.now()` have the same problem. If the project has no clock bean yet, add one
(`references/setup-test-clock.md`).

What the clock buys you:

- **Exact assertions.** Instead of sleeping inside a stub and asserting "at least 10 ms earlier", the stub advances the
  clock and the test asserts the exact instant.
- **Testable boundaries.** You can check "exactly one minute old is kept, one second more is purged". Wall-clock tests
  can only check "5 minutes ago" and "now".
- **A mutation check that bites.** Swapping the clock read back to `Instant.now()` should fail every time-dependent
  test.

How to use it:

- **Production:** add the clock to the constructor. For abstract bases, pass it through the subclasses.
- **Plain `DescribeSpec`:** build a test clock yourself and pass it to the class under test:

  ```kotlin
  val startOfTest = Instant.parse("2026-01-01T00:00:00Z")
  val testClock = TestClock(
      instant = startOfTest,
      zone = ZoneOffset.UTC,
  )

  beforeTest {
      testClock.setInstant(startOfTest)
  }
  ```

- **`@MicronautTest`:** inject the test clock bean. Check once that it really replaces the production clock (the
  context's clock bean *is* the test clock).
- **Reset to an absolute instant in `beforeTest`.** The clock is a singleton for the whole spec, so the previous test
  leaves it wherever it ended. Move it forward inside the test, including from mock `answers { }` to simulate time
  passing during a call. Don't rely on backward/forward pairs cancelling out: a failure partway through shifts the
  clock for every later test.
- **Derive expected values from the start instant** (`startOfTest.plusSeconds(90)`), never from `Instant.now()`. Don't
  use random values either.

## 6. Async, WebSockets and coroutines

Waiting in tests slows CI and invites flakes, so avoid needing it. Test bodies already run as coroutines, so don't wrap
them in `runBlocking`.

1. **Don't wait at all if you can avoid it.** Test the logic behind a scheduler or listener by calling it, not by
   waiting for the trigger. Prefer coroutines, and shape the code so a test waits for exactly its own work, in this
   order:
   1. **`suspend fun` when the caller can wait.** The test calls it and asserts; there's nothing to join.
   2. **Fire-and-forget: launch into a scope the class owns or injects, and return the `Job`.** Callers that mustn't
      wait ignore it; the test `join()`s it. Return a `Deferred` from `async` instead when the result or the failure
      matters. Joining every child of a shared scope (`scope.coroutineContext.job.children.toList().joinAll()`) is the
      fallback for code you can't change: it also waits for unrelated work.
      - `join()` doesn't rethrow. A failed job still joins normally, and a scope with a `CoroutineExceptionHandler`
        only logs the failure. Assert what the work did after joining, or `await()` a `Deferred`.
      - Turning an interface method from `Unit` into `Job` changes every mock of it: a `relaxUnitFun` mock now throws
        on the call. Stub it with a completed job, `every { sink.onX(any()) } returns Job().apply { complete() }`, in
        the `@MockBean` factory when the whole spec needs it.
   3. **Rewrite executor code on coroutines.** Code that hands work to an executor directly (`execute { }`,
      `submit { }`, a `Future`, a hand-built thread) should launch into a scope and return the `Job` instead (point 2).
      Blocking calls inside stay as they are: they run on the scope's dispatcher. If you're already changing that code,
      rewrite it as part of the change. Otherwise report it as a follow-up rather than widening the diff.
   - **Build scopes and hand-offs on Micronaut's managed executor, typed as `Executor`.** Don't start threads or build
     executors by hand. For a shared scope, see `references/setup-coroutine-scope.md`.

     ```kotlin
     class ExampleWorker(
         private val exampleService: ExampleService,
         @param:Named(TaskExecutors.BLOCKING)
         workExecutor: Executor,
     ) {
         private val workScope = CoroutineScope(SupervisorJob() + workExecutor.asCoroutineDispatcher())
     ```

     Typed as `Executor`, a test can pass a lambda. Typed as `ExecutorService`, it can't, and the dispatcher's type
     exposes a `close()` that would shut down Micronaut's shared pool (typing it as `Executor` only hides that method).
     - `Executor { task -> task.run() }` runs the work inline, so it's done when the call returns (for coroutines, up
       to the first suspension).
     - `Executor { task -> heldTasks.add(task) }` proves the caller doesn't wait: assert nothing ran and the returned
       job isn't complete, then run the held tasks (`while (heldTasks.isNotEmpty()) heldTasks.removeFirst().run()`)
       and join. Don't block a real executor thread on a latch for this.
   - **Add one `@MicronautTest` wiring test** that gets the real bean and checks, with `eventually`, that the work ran
     on the intended executor (for `BLOCKING`, `Thread.currentThread().isVirtual`). Micronaut creates controllers and
     WebSocket handlers on their first request, so a wrong `@Named` wouldn't fail at startup or in unit tests.
   - **Pick the executor on purpose.** From micronaut-context 5.1 source:
     - `TaskExecutors.BLOCKING` is virtual threads on JDK 21+, falling back to `IO`. Virtual threads are daemon
       threads.
     - `IO` is a cached platform pool. `SCHEDULED` backs `@Scheduled`.
     - Executors are closed with `shutdown()` (not `shutdownNow`) when the context stops, so running tasks aren't
       interrupted.
     - If the work must run on non-daemon platform threads, configure a dedicated pool under
       `micronaut.executors.<name>` (e.g. `type: fixed`, `number-of-threads: 1`) and inject `@Named("<name>")`.
       Micronaut's `NamedThreadFactory` makes non-daemon threads named `<name>-executor-thread-N`.
   - **Don't swap shared executors or scopes for same-thread ones globally** (in `application-test.yml`, or with a
     `@Replaces` on `TaskExecutors.BLOCKING`). Long-running jobs (ping loops, Redis subscriptions, blocking I/O) would
     block their callers, and ordering bugs between work that must not wait on each other would be hidden. Add the
     seam to the class under test instead.
2. **When the work really does happen elsewhere** (another thread, Redis pub/sub, a WebSocket frame), use Kotest's
   `eventually` and nothing else:

   ```kotlin
   eventually(5.seconds) {
       expectThat(receivedMessages).containsExactly(expectedMessage)
   }
   ```

   `io.kotest.assertions.nondeterministic.eventually` retries every 25 ms and returns the moment the block passes, so
   the duration is only an upper bound. It works for mock interactions too: put `verify(exactly = 1) { mock.foo() }`
   inside the block.
3. **Never** use `Thread.sleep`, `delay`, `verify(timeout = ...)`, bare `CountDownLatch.await()`, or hand-rolled
   polling loops. Existing tests that do are candidates for conversion to `eventually`.

**Flows.** Collect a finite flow with `toList()` or `first()`, wrapped in `withTimeout` so a flow that never emits
fails instead of hanging. For a flow that never completes (subscriptions), `launch { flow.collect { } }`, wait on a
`CompletableDeferred` the fake completes (with `withTimeout`), then `cancelAndJoin()` the collector and assert the
cleanup ran.

To prove something *didn't* happen, trigger a later marker and wait for it with `eventually`, then assert the earlier
thing never arrived. Close every WebSocket client and executor you open (`use { }` or `afterSpec`).

## 7. Assertions (Strikt)

- Assert the outcome, not just that something came back. After an HTTP call, check the status **and** the body fields
  **and** the DB state. A status-only, `isNotNull()`-only or size-only check proves little.
- Read DB state back through the data layer, as in the section 2 skeleton (Exposed DAOs inside `transaction { }`).
  Test bodies aren't wrapped in a transaction, so DAO access outside one throws. Don't name a local helper
  `transaction`: it shadows Exposed's.
- Inside `get { }`, write `this.` whenever a local or parameter has the same name. `get { quantity }.isEqualTo(quantity)`
  compares the local with itself and always passes.
- Prove filters and scoping with fixtures the filter must *exclude*, and check both sides: what one caller sees and
  what the other doesn't, with `containsExactly`. If every seeded row matches, the test passes without the filter.
- Exceptions: `expectThrows<HttpClientResponseException> { ... }.get { this.status }.isEqualTo(HttpStatus.NOT_FOUND)`.
  Use the specific type, never `Exception`. After a rejected write, assert the data is untouched.
- Use `isTrue()`/`isFalse()` rather than `isEqualTo(true)`. Use `containsExactly`/`containsExactlyInAnyOrder` over size checks.
- Every test must assert something. "Doesn't throw" isn't a behaviour; assert the state it leaves behind.
- Stay with Strikt. Don't mix in Kotest `shouldBe` or `shouldThrow`.

## 8. Naming and structure

- Nest as `describe("Subject") { describe("method or endpoint") { it("does X when Y") { } } }`. Use `context("when
  ...")` for a shared precondition. Name the `it` in present tense, so it reads as a sentence ("returns 403 for a
  widget owned by another tenant"). Add a one-line comment only when the reason isn't obvious from the name.
- For table-style cases, generate one `it` per case. Either use a `forEach` over the cases
  (`cases.forEach { case -> it(case.description) { ... } }`), or use Kotest's
  `withIts(nameFn = { ... }, ts = cases) { case -> ... }` from `io.kotest.datatest`.
- **Don't use `withData` in a DB spec.** In Kotest 6 it's an alias for `withContexts`, so each case is a group, and the
  `beforeEach` wipe, which only runs for `it`, skips it. Never loop over cases inside a single test, because the first
  failure hides the rest.
- Keep helpers local to the spec until two specs need them, then move them to a shared test package. Don't copy a
  whole spec to test a sibling feature; share the helpers instead.

## 9. Project style still applies to tests

Test code follows the project's style guide (AGENTS.md, CLAUDE.md or equivalent) the same way production code does. Existing tests
often drift from it, so don't copy their style. Apply it to test helpers, seeding calls and calls into the code under
test too; that's where the drift usually hides.

## 10. Smells in existing tests

When you borrow from an existing test, or are already in one, look for these. Each breaks a rule above:

- Wall-clock reads (`Instant.now()`, `LocalDate.now()`) or random data, in the test or the code under it (section 5).
- `Thread.sleep`, `delay`, `verify(timeout = ...)`, a latch awaited without a timeout, or a polling loop (section 6).
- A test that joins every child of a shared scope, or blocks an executor thread on a latch to prove a hand-off,
  because the code returns no `Job` and takes an `ExecutorService` (section 6).
- Production code that hands work to an executor with `execute`/`submit` instead of launching a coroutine (section 6).
- Stubs in `beforeEach` or a `describe` body, hidden by `relaxed = true` (section 3, rules 3 and 5).
- `every { x.foo() }` on the injected proxy, often next to a comment about restubbing (section 3, rule 2).
- A `@MockBean` stubbed or verified on a `suspend` function with a value class in its signature (section 3, rule 11).
- Logic or assertions in a `describe` body, or a clock mutated and never reset (sections 4 and 5).
- `@MicronautTest` plus a database for pure logic (section 1).
- Tests with no assertion, or only a status, `isNotNull()` or size check (section 7).
- A local compared with itself inside `get { }` (section 7).
- Cases looped inside one test (section 8).
- Specs disabled with a `!` prefix or commented out, often with a TODO. Fix them or delete them.
- WebSocket clients or executors that are never closed (section 6).
- Style drift: code that breaks the project's style guide, `isEqualTo(true)`, `shouldThrow` mixed with `expectThrows`
  (sections 7 and 9).

Fix the smells in the part of the test you're changing. Mention the rest when you report back instead of widening the
diff.

## 11. Workflow

1. Read the production code and its callers. Decide which behaviours matter, including failure paths, scoping and
   authorisation.
2. Pick the level (section 1).
3. Write the spec. Put it in the test tree under the same package as the class under test.
4. Run it. This needs Docker running for Testcontainers and the project's JDK:
   `./gradlew <module>:test --tests "<fully.qualified.SpecName>"`.
   - Confirm the tests actually ran by checking the counts in `<module>/build/test-results/test/TEST-*.xml`. A fast
     green build can mean nothing matched the filter.
   - When you changed production code, also run the other specs that build or call it (`grep` the class name in
     `src/test`). Micronaut creates controllers and WebSocket handlers lazily, so an injection mistake only shows when
     something requests the bean.
   - **If specs fail and you're not sure your change caused it, compare against a baseline** (`git stash -u`, `clean`,
     same specs, `git stash pop`) and CI before blaming your change. Say which it was when you report.
5. **Mutation-check.** Break the production line each test targets (or revert the fix), confirm the test fails for the
   right reason, then restore it and confirm the restore with `git diff`. A test that passes either way is decoration.
6. Run the project's formatter and linter (for ktlint: `./gradlew <module>:ktlintFormat`, then `ktlintCheck`).
7. When you report back, list the behaviours covered, what the mutation check showed, and anything you left untested
   and why.

## Keeping this skill current

This skill records facts that can go stale: library behaviour and versions. When you notice one no longer holds,
**flag it to the user. Don't work around it silently, and don't edit the skill yourself.**

- **What counts:**
  - A rule here doesn't match what you observe.
  - The resolved Kotest, micronaut-test or MockK version differs from the one listed at the top.
- **How to flag it:** say which statement is out of date and show the evidence: failing test output, library source,
  or file and line. Propose the exact wording change for the skill.
- **Then carry on** with the task using the behaviour you verified, and say that you did. The user decides whether
  and how to update the skill.
