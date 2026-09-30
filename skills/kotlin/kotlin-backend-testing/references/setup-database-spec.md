# Setup: DB base spec and seeding helper

Read this when a module's specs touch the database but it has no DB base spec (`DatabaseDescribeSpec` below) or
seeding helper (`TestSeeder` below), or when you need to change one.

## Why

- Every spec in a test run shares one database. Without a wipe, a test sees rows left by earlier tests, so results
  depend on test order.
- `@MicronautTest(transactional = true)` doesn't help when the data layer isn't Micronaut-managed (Exposed's
  `transaction { }`, for example), and Kotest setup isn't wrapped anyway. An explicit wipe is the only isolation.
- Wipe in `beforeEach`: Kotest runs it before every leaf test (`it`), not for `describe`/`context` groups.
- The base spec is also the one place for `@MockBean`s every DB spec needs (auth, for example).
- Seed through the real services, not raw SQL or DAOs: seeded data then respects the same invariants production data
  does (a parent that always gets a default child, derived fields, validation).

## Base spec

```kotlin
abstract class DatabaseDescribeSpec(
    body: DescribeSpec.() -> Unit = {},
) : DescribeSpec(body) {

    override suspend fun beforeEach(
        testCase: TestCase,
    ) {
        super.beforeEach(testCase)
        deleteAllTables()
    }

    // open, so a spec can override it (a non-admin user, for example)
    @MockBean(AuthClient::class)
    open fun authClient(): AuthClient {
        return mockk {
            coEvery { getUser(any()) } returns adminUser()
        }
    }
}

internal fun deleteAllTables() {
    transaction {
        exec("SET FOREIGN_KEY_CHECKS = 0;")

        // With FK checks off, ON DELETE CASCADE doesn't fire, so child tables are listed explicitly
        OrderLineTable.deleteAll()
        OrderTable.deleteAll()
        CustomerTable.deleteAll()

        exec("SET FOREIGN_KEY_CHECKS = 1;")
    }
}
```

- Every new table goes into `deleteAllTables()`, children before parents.
- Keep the default `@MockBean` strict, or `relaxUnitFun = true` at most. A fully relaxed default hides stubs that were
  discarded (see SKILL.md section 3, rule 3).
- `SET FOREIGN_KEY_CHECKS` is MySQL. On Postgres, `TRUNCATE ... CASCADE` all tables in one statement instead.

## Seeding helper

```kotlin
@Singleton
class TestSeeder(
    private val customerService: CustomerService,
    private val orderService: OrderService,
) {
    fun createCustomer(
        name: String = "Test Customer",
        identifier: String = UUID.randomUUID().toString(),
    ): CustomerDAO {
        return customerService.create(
            request = CustomerRequest.Create(
                name = name,
                identifier = identifier,
            ),
        )
    }

    fun createOrder(
        customer: CustomerDAO? = null,
        amountCents: Long = 500,
    ): OrderDAO {
        val orderCustomer = if (customer == null) {
            createCustomer()
        } else {
            customer
        }
        return orderService.create(
            customer = orderCustomer,
            amountCents = amountCents,
        )
    }
}
```

- Default every identifier to `UUID.randomUUID()` so stores the wipe doesn't reach (Redis, for example) never collide.
- Default every other field to a fixed value, never a random one or `Instant.now()`: tests assert on them.
- When a helper creates more than its name says (a parent, extra rows), say so in its KDoc. Tests that count rows need
  to know.
- A `@Singleton` in `src/test` is visible to every spec's context. That's fine for a seeder, which only has
  dependencies the app already has.

## Check it works

Two `it`s in one spec that each seed the same fixture and assert `containsExactly` on a list query both pass, in either
order.
