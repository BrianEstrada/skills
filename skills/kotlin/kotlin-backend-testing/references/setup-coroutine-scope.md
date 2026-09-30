# Setup: an app-wide coroutine scope

Read this when code launches background work and there's no app-wide scope for it, or when a test can't wait for the
work it started. SKILL.md section 6 covers the rules; this is the code.

## Why

- Work launched with `GlobalScope` or an ad-hoc `CoroutineScope(...)` belongs to nothing: shutdown can't cancel it and
  a test can't wait for it.
- One scope bean on Micronaut's managed executor keeps the threads under Micronaut's lifecycle, and gives shutdown one
  place to cancel and wait for everything still running.
- `SupervisorJob` keeps one failed job from cancelling the rest, and the `CoroutineExceptionHandler` makes sure a failure
  is logged rather than lost.
- Returning the `Job` from every launch lets a test wait for exactly the work it triggered, while production callers
  ignore it and never wait.

## Scope bean

```kotlin
@Singleton
class AppCoroutineScope(
    @param:Named(TaskExecutors.BLOCKING)
    workExecutor: Executor,
) {
    companion object {
        private val logger = KotlinLogging.logger { }
    }

    private val scope = CoroutineScope(
        SupervisorJob() +
            workExecutor.asCoroutineDispatcher() +
            CoroutineExceptionHandler { _, exception ->
                logger.error(exception) { "Unhandled exception in app coroutine scope" }
            },
    )

    fun launchJob(
        block: suspend CoroutineScope.() -> Unit,
    ): Job {
        return scope.launch(block = block)
    }

    @PreDestroy
    fun shutdown() {
        runBlocking {
            scope.cancel("Application shutting down")
            // Join the children: a cancelled SupervisorJob itself never completes
            withTimeoutOrNull(10.seconds) {
                scope.coroutineContext.job.children.toList().joinAll()
            }
        }
    }
}
```

- `Executor`, not `ExecutorService`: a test can pass a lambda, and the dispatcher's static type has no `close()`. At
  runtime it's the same dispatcher, whose `close()` would shut down Micronaut's shared pool, so never cast to call it.
- Add `MDCContext()` to the launch if the project logs with MDC, so launched work keeps the caller's log context.

## Using it

```kotlin
@Singleton
class AuditSink(
    private val appCoroutineScope: AppCoroutineScope,
    private val auditService: AuditService,
) {
    fun onOrderPlaced(
        event: OrderPlaced,
    ): Job {
        return appCoroutineScope.launchJob {
            auditService.record(
                event = event,
            )
        }
    }
}
```

## Testing it

In a plain `DescribeSpec`, build the scope on an executor the test controls. Build it and the mocks inside the test: a
plain spec gets no refresh, so shared ones would carry held tasks and recorded calls into the next test.

```kotlin
it("records the order without making the caller wait") {
    val heldTasks = ArrayDeque<Runnable>()
    val auditService = mockk<AuditService>(relaxUnitFun = true)
    val auditSink = AuditSink(
        appCoroutineScope = AppCoroutineScope(
            workExecutor = Executor { task -> heldTasks.add(task) },
        ),
        auditService = auditService,
    )
    val orderPlaced = OrderPlaced(
        orderId = 1L,
    )

    val job = auditSink.onOrderPlaced(
        event = orderPlaced,
    )

    coVerify(exactly = 0) { auditService.record(any()) }
    expectThat(job.isCompleted).isFalse()

    while (heldTasks.isNotEmpty()) {
        heldTasks.removeFirst().run()
    }
    job.join()

    coVerify(exactly = 1) { auditService.record(event = orderPlaced) }
}
```

`AuditService.record` is a `suspend fun` here, hence `coVerify`.

- When the hand-off itself isn't under test, `Executor { task -> task.run() }` is simpler: launch then runs inline, and
  `job.join()` covers anything that resumed elsewhere.
- `join()` doesn't rethrow. If the job fails, the handler logs it and `join()` returns normally, so always assert the
  work's effect after joining.

## Check it works

Delete the `join()` from a test that uses the real `BLOCKING` executor: it should start failing intermittently. With
the held-task executor, make `onOrderPlaced` record inline (`runBlocking`) instead of launching: `coVerify(exactly = 0)`
should fail every time. Deleting the `while` loop doesn't work as a check: the held tasks never run, so `join()` hangs.
