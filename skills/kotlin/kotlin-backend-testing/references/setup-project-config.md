# Setup: Kotest project config and Testcontainers

Read this when a module has no `io/kotest/provided/ProjectConfig.kt` yet, its `@MicronautTest` specs can't reach a
database or cache, or it uses Micronaut Test Resources. If the module already has one, check it matches and move on.

## Why

- Kotest finds `io.kotest.provided.ProjectConfig` by name. Without `MicronautKotest5Extension` registered there,
  `@MicronautTest` does nothing: no context, no injection, no `@MockBean`.
- Every spec class boots its own context, but the containers must outlive them all. Start them once per test run in
  `beforeProject`, before the first context resolves its config.
- Start containers with Testcontainers directly, not through Micronaut Test Resources. Test Resources runs a separate
  Gradle-managed server that starts containers on demand and fills in missing config behind the scenes. Starting them
  yourself is faster, and keeps each container's image, lifecycle and address in test code you can read and change.
- Pin the JVM time zone so date maths doesn't depend on the machine running the tests.
- MockK doesn't reset its thread-local recorder when an `every`/`verify` block throws, so every later test on that
  thread fails with confusing errors. `ResetMockKRecorder` resets it before each test, keeping the damage in the test
  that threw.
- Incremental KSP drops the service entries for `@MockBean` definitions (generated in a second round), so specs
  silently run against the real beans until the next clean build. Turn it off.

## Gradle

```properties
# gradle.properties
ksp.incremental=false
```

```kotlin
micronaut {
    testRuntime("kotest5")
}

dependencies {
    testImplementation(enforcedPlatform(mn.boms.kotest))
    testImplementation(mn.kotest.runner.junit5.jvm)
    testImplementation(mn.kotest.assertions.core.jvm)
    testImplementation(mn.mockk)
    testImplementation(libs.strikt.core) // io.strikt:strikt-core, from the project's version catalog
    testImplementation(platform(mn.boms.testcontainers))
    testImplementation(mn.testcontainers.core)
    testImplementation(mn.testcontainers.mysql)
}
```

## ProjectConfig

```kotlin
package io.kotest.provided

import io.kotest.core.config.AbstractProjectConfig
import io.micronaut.test.extensions.kotest5.MicronautKotest5Extension
import java.util.TimeZone

@Suppress("unused")
object ProjectConfig : AbstractProjectConfig() {
    override val extensions = listOf(ResetMockKRecorder, MicronautKotest5Extension)

    override suspend fun beforeProject() {
        TimeZone.setDefault(TimeZone.getTimeZone("UTC"))
        RedisTestContainer.start()
        ClickHouseTestContainer.start()
    }

    override suspend fun afterProject() {
        ClickHouseTestContainer.stop()
        RedisTestContainer.stop()
    }
}
```

```kotlin
package io.kotest.provided

import io.kotest.core.listeners.BeforeTestListener
import io.kotest.core.test.TestCase
import io.mockk.MockK
import io.mockk.MockKGateway

object ResetMockKRecorder : BeforeTestListener {
    override suspend fun beforeAny(
        testCase: TestCase,
    ) {
        MockK.useImpl {
            MockKGateway.implementation().callRecorder.reset()
        }
    }
}
```

## Containers

One object per service, started from `beforeProject`. Publish each address as a system property under the config key
the client reads. System properties are a Micronaut property source that wins over YAML, so the context picks it up
with no YAML entry. If the value has to be composed in YAML, publish its parts and reference them with placeholders
(`"jdbc:clickhouse://${clickhouse.host}:${clickhouse.port}"`).

### Redis

```kotlin
object RedisTestContainer {
    private val container = GenericContainer(DockerImageName.parse("redis:7"))
        .withExposedPorts(6379)
        .waitingFor(Wait.forLogMessage(".*Ready to accept connections.*\\n", 1))

    fun start() {
        if (!container.isRunning) {
            container.start()
            System.setProperty("redis.uri", "redis://${container.host}:${container.firstMappedPort}")
        }
    }

    fun stop() {
        container.stop()
    }
}
```

### ClickHouse

Wait on its HTTP `/ping`, and allow a longer startup timeout than the default:

```kotlin
object ClickHouseTestContainer {
    private val container = GenericContainer(DockerImageName.parse("clickhouse/clickhouse-server:26.1-alpine"))
        .withExposedPorts(8123)
        .withEnv("CLICKHOUSE_USER", "default")
        .withEnv("CLICKHOUSE_PASSWORD", "default")
        .withEnv("CLICKHOUSE_DEFAULT_ACCESS_MANAGEMENT", "1")
        .waitingFor(Wait.forHttp("/ping").forPort(8123).forStatusCode(200))
        .withStartupTimeout(Duration.ofSeconds(120))

    fun start() {
        if (!container.isRunning) {
            container.start()
            System.setProperty(
                "clickhouse.jdbc-url",
                "jdbc:clickhouse://${container.host}:${container.firstMappedPort}",
            )
        }
    }

    fun stop() {
        container.stop()
    }
}
```

### MySQL or Postgres

The Testcontainers JDBC URL is simpler here: the driver starts the container on first connection, and
`TC_DAEMON=true` keeps it running between connections. It needs `testcontainers-mysql` (or `-postgresql`) on the test
classpath.

```yaml
datasources:
  default:
    url: "jdbc:tc:mysql:8.0:///app_test?TC_DAEMON=true"
    username: "root"
    password: ""
```

## Replacing Micronaut Test Resources

Signs a module uses it: the `io.micronaut.test-resources` Gradle plugin, a `testResources { }` block, `test-resources:`
keys in YAML, or config keys (a datasource URL, `redis.uri`) that nothing in `application-test.yml` sets.

1. List every key Test Resources was supplying: the keys the app reads that no YAML or system property sets for tests.
2. Remove the plugin, the `testResources { }` block and the `test-resources:` YAML.
3. Add a container object per service (above), start it in `beforeProject`, and publish its keys. For a JDBC database,
   set the `jdbc:tc:` URL in `application-test.yml` instead.
4. Run one `@MicronautTest` spec per service. A key you missed fails with a missing-property or unresolved-placeholder
   error once the bean that reads it is created.

## Check it works

A `@MicronautTest` spec with one `it` that injects a repository and reads from it passes, and
`build/test-results/test/TEST-*.xml` shows the test ran.
