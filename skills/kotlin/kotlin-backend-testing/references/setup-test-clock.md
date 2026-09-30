# Setup: an injectable clock and a test clock

Read this when production code reads the time and the module has no clock bean yet, or a spec needs to control time.
SKILL.md section 5 covers how to use the clock in tests.

## Why

- Code that calls `Instant.now()` can only be tested with "roughly now" assertions and sleeps. With an injected clock,
  tests set the exact time, test boundaries to the second and don't wait.
- Replacing the `Clock` bean in test contexts means every bean that reads the time gets the test clock, with no test
  wiring per class.
- One `TestClock` bean is both the context's `Clock` and the handle specs inject, so moving it in a spec moves time
  for the code under test.

## Production

Provide `java.time.Clock` as a bean and inject it wherever the time is read. A thin wrapper interface around it is
fine if the project prefers one; the test setup is the same.

```kotlin
@Factory
class ClockFactory {
    // A Clock is also an InstantSource, so Micronaut's own InstantSource bean would make that lookup ambiguous
    @Singleton
    @Replaces(bean = InstantSource::class, factory = InstantSourceFactory::class)
    fun providesClock(): Clock {
        return Clock.systemUTC()
    }
}

@Singleton
class InvoiceService(
    private val clock: Clock,
) {
    fun isOverdue(
        invoice: Invoice,
    ): Boolean {
        return invoice.dueAt.isBefore(clock.instant())
    }
}
```

## Tests

Kotest's `io.kotest.extensions.clock.TestClock` (from `kotest-extensions-jvm`, pulled in by the runner) is a `Clock`
you can set and move.

```kotlin
@Factory
class TestClockFactory {
    companion object {
        const val STARTING_DATE_STRING = "2026-01-01T00:00:00Z"
    }

    private val testClock = TestClock(
        instant = Instant.parse(STARTING_DATE_STRING),
        zone = ZoneOffset.UTC,
    )

    // With `factory` set, Micronaut ignores `bean` and replaces every ClockFactory bean, so keep ClockFactory to one
    @Singleton
    @Replaces(bean = Clock::class, factory = ClockFactory::class)
    fun providesTestClock(): TestClock {
        return testClock
    }
}
```

In a `@MicronautTest` spec, inject `TestClock` and reset it in `beforeTest`:

```kotlin
@MicronautTest
class InvoiceServiceTest(
    private val invoiceService: InvoiceService,
    private val testClock: TestClock,
) : DescribeSpec({
    val startOfTest = Instant.parse(TestClockFactory.STARTING_DATE_STRING)

    beforeTest {
        testClock.setInstant(startOfTest)
    }

    it("marks an invoice overdue one second after it's due") {
        val invoice = Invoice(
            dueAt = startOfTest,
        )

        testClock.plus(1.seconds)

        expectThat(invoiceService.isOverdue(invoice = invoice)).isTrue()
    }
})
```

In a plain `DescribeSpec`, construct a `TestClock` and pass it to the class under test directly.

## Check it works

Change one `clock.instant()` in the code under test back to `Instant.now()`. The time-dependent tests for it should
fail. Restore it.

Once, assert in a `@MicronautTest` spec that `getBean(Clock)` and `getBean(InstantSource)` both return the injected
`TestClock` and that `getBeansOfType(InstantSource)` has size 1. A leftover clock bean otherwise resolves silently.
