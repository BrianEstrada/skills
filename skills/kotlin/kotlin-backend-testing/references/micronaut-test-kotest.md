# Micronaut Test for Kotest, distilled

This is the official Micronaut Test guide (micronaut-test 5.1.x) cut down to the Kotest parts. It adds
what the docs don't say, checked against the micronaut-test-kotest5 5.1.1 and Kotest 6.1.11 sources. Spock, JUnit,
Maven, REST Assured, Netty leak detection and type pollution are left out.

## Setup

- `io/kotest/provided/ProjectConfig.kt` registers `MicronautKotest5Extension` and starts the Testcontainers in
  `beforeProject`. If a module lacks it, see `setup-project-config.md`.
- `testRuntime("kotest5")` in the Micronaut Gradle plugin block, with `mn.kotest.runner.junit5.jvm`. It resolves to
  Kotest 6.1.11, which also pulls `kotest-runner-junit6-jvm`.
- `application-test.yml` is activated by the default `test` environment.

### Kotest 5 → 6 renames you'll meet in old snippets

| Kotest 5 | Kotest 6 |
|---|---|
| `testCase.name.testName` | `testCase.name.name` |
| `io.kotest.core.test.TestResult` | `io.kotest.engine.test.TestResult` |
| `override fun extensions() = listOf(...)` | `override val extensions = listOf(...)` |
| `io.kotest.data.forAll/row` in core | needs `kotest-assertions-table`. Without it, use `forEach` or `withIts`. |

## `@MicronautTest`

`io.micronaut.test.extensions.kotest5.annotation.MicronautTest`. It turns the spec into a bean and starts a context
**per spec class**. Tests run against the real application, and nothing in Micronaut itself is mocked.

| Member | Default | Notes |
|---|---|---|
| `environments` | `["test"]` | Leave as is. Setting it replaces `test`, so include `"test"` if you add one. |
| `propertySources` | none | Extra YAML or properties files. Prefixes: `classpath:`, `file:`, or a bare name relative to the spec's package. |
| `startApplication` | `true` | Starts the embedded server (random port, from `micronaut.server.port: -1`). |
| `rebuildContext` | `false` | Rebuilds the whole context when a per-test `@Property` changes, which is slow. Prefer a builder-started context (below). |
| `transactional` / `rollback` / `transactionMode` | | Doesn't help when the data layer isn't Micronaut-managed (Exposed, for example), and the docs note Kotest setup and cleanup aren't wrapped anyway. Isolate with a DB base spec (`setup-database-spec.md`). |
| `packages`, `application` | | Only for classpath-scanning integrations. Not needed. |

### Injection

- **Constructor injection** is the norm: `class XTest(private val service: XService, @param:Client("/") private val httpClient: HttpClient) : DescribeSpec({...})`.
  Inject `ApplicationContext` or `EmbeddedServer` the same way when you need them.
- Caveats that come from constructor injection:
  - `TestPropertyProvider` only works on a spec with **no constructor parameters**, because the properties are read
    before the context exists. Use field injection (`@Inject lateinit var`) in that case.
  - `@Requires` on the spec class doesn't work with constructor injection. Kotest must construct the spec either way.
- Eager singleton initialisation, if enabled, can break injecting an `HttpClient` into the spec. If it's
  on, create the client lazily from `server.applicationContext`.

### Properties

- `@Property(name = "x", value = "y")` on the spec class adds a property to that spec's context.
- `@Property` on a spec *function* works only for `AnnotationSpec`-style method tests, because the extension looks up
  a member function named like the test. It does nothing for `DescribeSpec` `it` tests.
- For config variants, start a separate context in a plain `DescribeSpec`. It's fast, explicit, and can't leak into other
  tests:

  ```kotlin
  fun disabledContext(): ApplicationContext {
      return ApplicationContext
          .builder()
          .environments("test")
          .properties(mapOf("payments.enabled" to "false"))
          .start()
  }

  it("registers no payment client") {
      disabledContext().use { applicationContext ->
          expectThat(applicationContext.containsBean(PaymentClient::class.java)).isFalse()
      }
  }
  ```

## `@MockBean`

`io.micronaut.test.annotation.MockBean(Replaced::class)` goes on a function in the spec's class body, or in a base spec,
that returns the mock. It's an alias for `@Replaces`, meta-annotated `@Refreshable("micronaut.test.active.mocks")`.
It replaces the bean for **this spec's context only**, and collaborators get a proxy that points at the current mock.

The docs say "for each iteration of the test the mock is refreshed". Here's what that means in practice (from the source,
then verified with scratch specs):

- `AbstractMicronautExtension.beforeEach` fires a `RefreshEvent` on the mocks key **before every Kotest test case**,
  containers included. `RefreshScope` disposes the mock, and the next call through the proxy re-runs the factory.
- Kotlin injects the **proxy**, not the mock. `getMock(proxy)` (`MicronautKotest5Extension.getMock`) returns the current
  target, creating it if needed. Resolve it into a local **before** `every`/`verify`. Creating the target inside a
  MockK recording block makes `RefreshScope` store the lock under a hash MockK returned mid-recording. The next refresh
  then throws `IllegalStateException: No lock present for object: X(#n)` from the test's setup.
- Ordering within a leaf test:
  1. The spec's `beforeEach`, both the `override` and the DSL `beforeEach { }`.
  2. The Micronaut refresh.
  3. The DSL `beforeTest { }`.
  4. The test body.

  Stubs set in step 1 or in a container body are discarded. Steps 3 and 4 are safe.
- Stubs inside the factory (`mockk { every { ... } returns ... }`) are re-applied on every refresh. That's the place for
  spec-wide defaults.
- The proxy is generated by KSP, which computes the mangled JVM name of a `suspend` function with a value class in its
  signature as if it weren't `suspend` (e.g. the proxy overrides `foo-3kimfxY`, kotlinc emits `foo-8Hf5fzo`); see
  SKILL.md section 3, rule 11. To check, `javap -p` the bean class (`build/classes/kotlin/{main,test}`) and the
  `$<Spec>$<Type>N$Definition$Intercepted` proxy (`build/generated/ksp/test/classes`, in the spec's package).

### Replacing factory-produced beans

If the real bean comes from a `@Factory` method, `@MockBean(Type::class)` still works when the type is unique. For
qualified beans, use `@MockBean(Type::class, named = "...")`, or see Micronaut's factory-replacement docs.

## `@Sql`

`io.micronaut.test.annotation.Sql` runs SQL scripts against a `DataSource` bean at `BEFORE_CLASS` (the default),
`BEFORE_METHOD`, `AFTER_METHOD` or `AFTER_CLASS`. Prefer a seeding helper that goes through the real
services (`setup-database-spec.md`): seeded data then respects the app's invariants, which raw SQL skips.

## Concurrency (Kotest 6)

Spec-level `testExecutionMode = TestExecutionMode.Concurrent` runs root tests in parallel. Don't use it with
a DB base spec or anything that shares the test clock, Redis keys or mocks. It's only safe for pure unit specs.
