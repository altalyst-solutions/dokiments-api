# Instructions for AI coding agents

This file is the single source of instructions for AI agents working in this repository. GitHub Copilot reads it
directly, and `CLAUDE.md` imports it for Claude Code. Edit this file, not a copy.

## About the project

`dokiments-api` is the backend API of [Dokiments](https://dokiments.com), a business-document workspace (templates,
documents, clients, document sharing and e-signing). The web app is a separate Next.js project that forwards `/api/*`
requests to this service.

- Java 25, Spring Boot 4.2 (Spring Framework 7), Gradle with the Kotlin DSL.
- Data lives in **Firestore**, accessed with the Firebase Admin SDK. Users sign in with **Firebase Auth**.
- Sessions are HttpOnly cookies backed by **Redis** (Spring Session).
- Runs as a **Docker** image. It must stay portable across container platforms.

The API contract is fixed by the existing web app: keep the same paths, request and response bodies, status codes and
the `{ "error": "..." }` error shape. Changing any of them breaks the UI.

Spring Boot 4 renamed and reorganised many modules, starters, packages and properties compared with Boot 3 (for
example `spring-boot-starter-webmvc`, `spring.session.data.redis.*`, Jackson 3 under `tools.jackson`). Don't rely on
memory for names: check the jars in the Gradle cache or the official docs before using one.

## Commands

| Task | Command |
| --- | --- |
| Fast tests (unit and architecture, no Docker) | `./gradlew test` |
| Integration tests (needs Docker) | `./gradlew integrationTest` |
| Everything: format check, compile checks, both test suites, coverage | `./gradlew build` |
| Fix formatting | `./gradlew spotlessApply` |
| Run locally (`dev` profile; starts Redis and the Firebase emulators from `compose.yaml`) | `./gradlew bootRun` |
| Run the API as a container with its services | `docker compose --profile full up --build` |
| Build the image | `docker build -t dokiments-api .` |
| Rewrite `docs/openapi.yaml` after an intended API change (needs Docker) | `./gradlew updateOpenApi` |
| IntelliJ inspections (needs IntelliJ IDEA) | `scripts/inspect.sh` |
| Fill the local emulator with the template catalog (emulators running) | `scripts/seed-local-catalog.sh` |
| Test the release script | `python3 -m unittest discover -s scripts -p 'test_*.py'` |
| See the next release's version and notes (only reads the repository) | `scripts/release.py --notes /tmp/notes.md` |

## Finding and fixing problems

Developers see problems in their editor's Problems view, which you usually can't. Check for them yourself as you work
and before saying a change is done:

1. `./gradlew spotlessApply`.
2. `./gradlew build`. It runs the formatting check, every compiler warning, Error Prone, NullAway, the architecture
   tests and both test suites, and fails on any of them. This is the reference: CI runs exactly this.
3. `scripts/inspect.sh`, when IntelliJ IDEA is installed. It runs IntelliJ's own inspections (Spring configuration,
   YAML, Gradle scripts, Markdown, spelling), which the build doesn't cover. Exit code `1` means problems were found;
   `2` means part of the project couldn't be inspected, which you must report, never treat as clean. Where IntelliJ
   isn't available (for example in WSL, or in CI), say that this step was skipped.
4. Fix every problem and repeat until all of them are clean.

The build treats every compiler and Error Prone warning as an error, so don't silence one to make it pass: fix the
code. Suppress a finding (`@SuppressWarnings`) only when it is a false positive, with a comment explaining why, for
example a field that a framework reads by reflection. Add to the `ACCEPTED` list in `scripts/inspect.sh` only with a
reason. Watch for fixes that trade one finding for another.

Don't trust a quiet checker. If a check reports nothing where you expected a finding, find out why before relying on
it.

## Documentation

Developer documentation lives in `docs/`, with `README.md` as the front page and index. When a change adds or changes
a command, convention or setting, update the guide that covers it:

- `docs/getting-started.md`: installing the tools on macOS, Linux and Windows (WSL 2), troubleshooting.
- `docs/ide-setup.md`: IntelliJ IDEA and VS Code.
- `docs/local-development.md`: running locally, local data, containers, the Docker image.
- `docs/configuration.md`: environment variables, profiles, `.env`, endpoints, error responses.
- `docs/testing-and-quality.md`: tests, the build's checks, inspections, CI.
- `docs/architecture.md`: modules and the hexagonal layout.
- `docs/contributing.md`: branches, commits, pull requests, versioning.
- `docs/releases-and-deployments.md`: deployments to staging and production, releases, their settings, rolling back.

Keep the README short: it links to the guides rather than repeating them.

## Architecture

The code is a modular monolith in hexagonal (ports and adapters) style, organised by feature.

Each direct sub-package of `com.dokiments` is a module, verified by Spring Modulith:

- Feature modules: `auth`, `users`, `documents`, `sharing`, `clients`, `templates`, `notifications`, `feedback`,
  `promo`, `newsletter`.
- `shared`: small types every module may use (for example `SignedInUser`, `EmailAddresses`, `TypedText`). Keep it
  minimal.
- `platform`: technical setup only (security, configuration, error handling, Firestore, HTTP clients, email,
  observability). It must never depend on a feature module.

Packages inside a feature module `com.dokiments.<module>`:

- `domain`: pure Java models, business rules, domain events and exceptions.
- `application.port.in`: use cases (interfaces) and their commands.
- `application.port.out`: what the use cases need from outside, such as repositories and senders.
- `application.service`: the use case implementations.
- `adapter.in`: web controllers and their DTOs, event listeners.
- `adapter.out`: Firestore repositories and entities, clients for external services.

Rules, enforced by `HexagonalArchitectureTest` (ArchUnit) and `ModularityTest` (Spring Modulith):

- Dependencies point inwards: `adapter` uses `application`, which uses `domain`.
- `domain` has no Spring, Jakarta, Google/Firebase or Jackson imports, so business rules are testable without a
  framework.
- `application` doesn't use HTTP, servlets, JSON or Firestore types.
- Inbound and outbound adapters never call each other directly.
- A module's base package is its public API, and its sub-packages are internal. Other modules use only base-package
  types, a `@NamedInterface`, or application events. No cycles between modules.
- Keep three kinds of model apart: web DTOs (the API contract), domain models (the rules) and Firestore entities (the
  stored shape). Map between them instead of reusing one class for several roles.
- Side effects such as sending email happen in listeners reacting to domain events, not inline in a use case.
- A new module needs a `package-info.java` with `@NullMarked` and `@ApplicationModule(displayName = "...")`, and must
  be added to `FEATURE_MODULES` in `HexagonalArchitectureTest`.
- The `newsletter` module is the reference for a new module: its layout, naming, validation split and tests are
  described in `docs/architecture.md` ("Building a feature module"). Follow it unless there is a reason not to.
- Use cases take the shared `java.time.Clock` bean instead of calling `Instant.now()`, so tests can fix the time.

## Code style

- Formatting is palantir-java-format (120 columns) through Spotless, and ktlint (IntelliJ style) for `*.gradle.kts`.
  Don't hand-format: run `./gradlew spotlessApply`.
- Editor setup is shared in `.vscode/extensions.json`, `.vscode/settings.json`, `.idea/externalDependencies.xml`,
  `.idea/palantir-java-format.xml` and `.idea/inspectionProfiles/Project_Default.xml` (inspection settings, which
  `scripts/inspect.sh` uses too). When recommending an extension or plugin, add it there and check that it
  exists and is maintained.
- Use **records** for DTOs, commands, value objects and events. **Lombok is not used** and an architecture test
  rejects it.
- Constructor injection only, never `@Autowired` on fields. A single constructor needs no annotation.
- Null safety: everything under `com.dokiments` is non-null by default (NullAway in JSpecify mode fails the build).
  Mark anything that can be null with `org.jspecify.annotations.Nullable`.
- Blocking code is fine and expected: the app runs on virtual threads. Don't introduce WebFlux or reactive types.
- Log with SLF4J. Never use `System.out`, `System.err` or `java.util.logging`.
- Never log tokens, passwords, session contents or other secrets.
- Configuration comes from environment variables, bound with `@ConfigurationProperties` classes. Never hard-code
  URLs, keys or environment-specific values. Secrets may instead come from a mounted properties file keyed by the
  variables' names, read with `SPRING_CONFIG_IMPORT` (see "Secrets in a file" in `docs/configuration.md`). Don't use platform-specific SDKs (for example Spring Cloud GCP); the
  service must run on any container platform.
- Error Prone runs on every compile. Fix its findings rather than suppressing them.

## API description

- `docs/openapi.yaml` is the committed description of the API, generated by springdoc. `OpenApiSpecIT` fails when
  the code no longer matches it. When a change to an endpoint is intended, run `./gradlew updateOpenApi` and include
  the file; when it isn't, the failure means the contract changed by mistake: fix the code.
- Describe each controller with `@Tag` and each endpoint with `@Operation` (summary, and a description of anything
  the web app relies on). Give the operation an `operationId` when its method name is a common one (`list`, `get`,
  `save`), because springdoc numbers clashing names, and adding an endpoint would otherwise rename an existing one.
- springdoc also names each schema after its class's simple name, so every record in an `adapter.in.web` package needs
  a name no other module uses (`ApiSchemaNamesTest` checks this). Two `StyleResponse` records would share one schema. Add `@ApiResponse` only for errors specific to the endpoint: `400` for a body, `500` and
  `503` are added to every endpoint by `platform.apidocs.OpenApiConfiguration`.
- Swagger UI and `/v3/api-docs` exist only in the `dev` profile. Never enable them elsewhere.
- The API reads and writes JSON only (`platform.web.JsonOnlyConfiguration`). Don't add other body formats.

## Auth and sessions

- Who sent a request comes from `auth.adapter.in.web.SessionAuthenticator`, which implements
  `platform.security.RequestAuthenticator`. A controller in `auth` reads the signed-in session with
  `@AuthenticationPrincipal AuthSession`; a controller in another module reads only the user's ID, address
  and name, with `@AuthenticationPrincipal SignedInUser` (`shared`). Never read cookies or the HTTP session yourself.
- A user's own data is reached through a path built from `SignedInUser.uid()`, never from an ID in the request
  alone (for example `users/{uid}/clients/{clientId}`), so someone else's data answers `404` like data that doesn't
  exist. The `clients` module is the reference for such endpoints.
- A session ends one day after sign-in (`AuthSession.MAX_AGE`), and refreshing the Firebase tokens must never move
  that. Only signing in and signing up start a session (`SessionStore.start`, which also issues a new session ID).
- The session is stored as JSON text, never as Java objects, so a change in its shape signs people out instead of
  failing requests.
- Firebase tokens never appear in responses or logs: the `toString` of everything holding them leaves them out.
- Every request that changes something needs the CSRF token (`X-XSRF-TOKEN` from the `XSRF-TOKEN` cookie). Only an
  endpoint that uses no session may be exempted, in `platform.security.CsrfExemptions`.
- Firebase Auth's refusals arrive as `IdentityProvider.Refused`, with Firebase's code and the web app's message for it
  (see `auth.adapter.out.firebase.FirebaseErrors`). The use case decides what a refusal means: `401` when signing in
  or up, `400` for a change to the account, `403` with `REAUTH_REQUIRED` or `429` for the codes that call for them.
  Keep the messages' wording: the web app shows them.
- Signed-in routes are opened with `.authenticated()` in `SecurityConfig`, and document their `401` with
  `@ApiResponse`. A change that gets new Firebase tokens stores the session again with `SessionStore.update`.
- Google sign-in redirects to `/sign-in?error=google_failed` on any failure, never answering an error body: the browser
  is on a page load, not a call from JavaScript. Where to land afterwards is only a path on this site
  (`auth.domain.ReturnPath`).
- Locally and in tests, Firebase Auth is the emulator with the `demo-dokiments` project, like Firestore.

## Errors

- For an expected failure, throw one of the exceptions in `com.dokiments.shared.error` (`InvalidRequestException`,
  `UnauthenticatedException`, `ForbiddenException`, `NotFoundException`, `ConflictException`, `GoneException`,
  `TooManyRequestsException`, `UpstreamUnavailableException`). `platform.web.ApiExceptionHandler` turns them into the
  status code and the `{ "error": "..." }` body. Never build error responses in controllers.
- The exception's message is sent to the client as is, so it must be written for users and never contain internal
  details. Put diagnostic information in the `cause`, which is logged only.
- Text fields in request bodies accept only text (`platform.web.StrictJsonConfiguration`), as the web app's checks
  do: `{"phone": 123}` is an invalid body.
- An error carries a `code` (`DokimentsException.publicCode`) only when the web app acts on it in code, such as
  `REAUTH_REQUIRED`. Never add one just to describe the error. The same goes for extra fields next to `error`
  (`DokimentsException.publicFields`), such as an invitation's masked `invitedEmail`.
- For a more specific failure in a module, extend the matching type (for example a `DocumentLockedException` extending
  `ConflictException`). Don't add new types to the sealed `DokimentsException` hierarchy without also mapping them in
  `ApiExceptionHandler`; the compiler enforces this.
- Answer "exists but belongs to someone else" exactly like "doesn't exist" (`NotFoundException`), so IDs can't be
  probed.
- An unreachable external service is `UpstreamUnavailableException` (`503`), never `401` or `400`.
- Keep the generic messages in `platform.web.ErrorMessages` worded exactly as they are: the web app shows them.

## Firestore

- The web app's `firestore.rules` don't protect anything here: the Admin SDK ignores them. Every access check those
  rules make for the web app (who may read or change a document) must be made in this code instead, and tested, as
  `sharing` does for shared copies.
- Firestore code lives only in `adapter.out` packages (the architecture tests reject it elsewhere). Inject the shared
  `com.google.cloud.firestore.Firestore` bean; never create a client yourself.
- Wait for every call with `platform.firestore.FirestoreCalls.await(...)`. An unreachable Firestore becomes
  `UpstreamUnavailableException` (`503`) on its own. For expected rejections, catch `FirestoreCallException` and check
  `code()`, for example `ALREADY_EXISTS` becomes a `ConflictException`.
- Convert times with `FirestoreCalls.toTimestamp` and `toInstant`. Firestore keeps microseconds, not nanoseconds, and
  these helpers make that explicit.
- Locally and in tests, Firestore is always the emulator with the `demo-dokiments` project. Never change that to a
  real project: `FirestoreProperties` refuses to start with one where the emulator is required.
- The local and test emulators (Auth and Firestore) come from `docker/firebase-emulators`, one image for both.
  `compose.yaml` and the `buildFirebaseEmulatorsImage` Gradle task build it. Change the Firebase CLI version only
  through its `package.json` and `package-lock.json`, generated against the public npm registry (see its `.npmrc`).

## Calling external services

- Calls to external services (Firebase Auth's REST API, Google sign-in, Resend) live only in `adapter.out` packages
  (the architecture tests reject them elsewhere). Inject Spring Boot's `RestClient.Builder`, set the base URL and
  build the client. Never create an HTTP client yourself (`RestClient.create()`, `HttpClient.newHttpClient()`): it
  would miss the timeouts and retries.
- `platform.http` applies these to every client from the builder: per-attempt and total time limits, retries only
  when sending again is certainly safe, and a service that can't be reached or answers `5xx` or `429` becomes
  `UpstreamUnavailableException` (`503`) on its own. Don't add retries of your own.
- Handle the `4xx` answers that mean something for the service with `onStatus(...)`, for example Firebase's
  `INVALID_LOGIN_CREDENTIALS` becomes an `UnauthenticatedException`. An unhandled one is a bug and answers `500`.
- Never put keys or tokens in the URL: send them in a header (for Google APIs, `X-Goog-Api-Key`). URLs end up in
  logs and exception messages.

## Email

- Send email only through `platform.email.EmailSender`, from an outbound adapter called by a listener reacting to a
  domain event, never inline in a use case. `send` never throws: it returns `EmailResult.Sent` or `NotSent` with a
  reason, and a failed email must never fail the action that caused it.
- The use case publishes the event with Spring's `ApplicationEventPublisher`. The listener lives in `adapter.in`, is
  marked `@Async` (so the request doesn't wait for the email) and calls a use case, which sends through an outbound
  port, because adapters never call each other. `sharing` (`DocumentSigned`) is the reference. Its integration test
  replaces `EmailSender` with `@MockitoBean` and verifies with a timeout, because the email goes after the answer.
- With `ASYNC_INLINE=true` (`platform.async.AsyncConfiguration`, for Cloud Run's request-based billing), `@Async`
  listeners run on the request's thread before it answers. So publish an event only once what it reports is saved,
  never inside a Firestore transaction, which can be retried. What a listener throws is logged by Spring's async
  support in both modes, never passed to the request.
- Each email has two templates in `src/main/resources/email/`, `<name>.html` and `<name>.txt`, built on `layout.html`
  and `footer.txt`. Keep to what mail clients support: tables for layout, inline styles only, absolute links, no SVG.
  Comments in templates use `<!--/* ... */-->`, so they are removed instead of being sent.
- Clean anything a user typed with `EmailLabels.clean` (or `EmailLabels.person`) before it goes into a subject or an
  email, and format times with `EmailLabels.utcTime`.
- Give every email an idempotency key from `IdempotencyKeys.hashed(...)`, built from what makes it unique, never from
  the time of sending.
- Never log full email addresses or email contents outside `dev`.
- Locally and in tests, only the allow list receives email (`restrict-recipients`). Never change that.

## Observability

- Tracing and metrics come from Spring Boot and OpenTelemetry (`platform.observability`). Requests, Firestore calls,
  Redis commands and `RestClient` calls are recorded already; don't add spans or timers for them.
- Every log line written during a request carries its trace ID (`trace.id`), which is also returned as `X-Trace-Id`.
  Don't log your own request IDs.
- For a business metric, use Micrometer's `MeterRegistry` with a `dokiments.` name and a small, fixed set of tag
  values (never IDs, emails or other values that grow without limit), like `dokiments.emails`.
- Exports are configured only with the standard `OTEL_*` variables. Never hard-code a collector address or a vendor
  exporter.

## Comments

- Comments explain **why**, in full sentences, with enough detail for someone new to the code. Don't restate what the
  code obviously does.
- No decorative formatting: no separator or banner lines (`// --- Section ---`, `# ------`), no em dashes, no
  arrow-aligned lists. A section heading is a plain one-line comment, such as `// Web / API`.
- Only refer to things that exist in this repository. Don't mention plans, phases, tickets or decisions that live
  elsewhere, or details of anyone's own machine or network setup. Describe such things generically (for example "a
  TLS-inspecting proxy").

## Security

- Security is deny-by-default (`platform/security/SecurityConfig`). Open each new endpoint explicitly and
  deliberately: as public, or as signed-in only.
- The request cache is disabled on purpose. Re-enabling it creates a Redis session for every rejected anonymous
  request.
- Error responses must never include stack traces, exception names or internal messages.
- Upstream outages (Firebase, Google, Resend or Redis unreachable) answer `503`, never `401`. For Redis that is done
  by `platform.web.RedisOutageFilter` and `ApiExceptionHandler`, which recognise its failures with `RedisOutage`.

## Configuration and profiles

- `application.yml` holds production-safe defaults. Running without a profile must never be less safe than `prod`.
- `application-dev.yml` holds local conveniences and is activated by `./gradlew bootRun`.
- `application-prod.yml` holds only what differs in production. The Docker image sets `SPRING_PROFILES_ACTIVE=prod`.
- `src/test/resources/application-test.yml` is used by integration tests.
- Required settings, such as `REDIS_URL`, have no default in the base configuration so a misconfigured deployment
  fails at startup.
- Application settings are bound into `platform.config.DokimentsProperties` (prefix `dokiments`), with each
  environment variable and its default mapped in `application.yml`. Read settings from there, not with `@Value`.
- Local development settings live in a git-ignored `.env`, read by Docker Compose and by the `dev` profile only.
  Every setting has its default in `.env.example`. When adding one, add it to `.env.example` and to the "Local settings"
  table in `docs/configuration.md`. Never read `.env` outside the `dev` profile, and never put secrets in it.

## Tests

- Unit tests are plain JUnit 5 and AssertJ. Domain and application tests use in-memory fakes of the ports rather than
  mocks where practical.
- Integration tests use `@IntegrationTest` (full Spring context, `test` profile, Testcontainers). Tests that don't
  start Spring use `@Tag(IntegrationTest.TAG)`. Both run only in `./gradlew integrationTest`.
- Container images for tests are pinned in `support/TestImages`, and must match `compose.yaml`.
- Firestore tests use the emulator with a `demo-` project ID and must assert the client points at the emulator, never
  at `firestore.googleapis.com`.
- Every behaviour change comes with tests. For a fix, write a test that fails without it.

## Dependencies

- All versions live in `gradle/libs.versions.toml`. Libraries managed by the Spring Boot or Spring Modulith BOM are
  declared without a version.
- Add a dependency only when code uses it, and check the latest stable version on Maven Central rather than guessing.
  Don't use milestones or release candidates.
- When a vulnerable version arrives through another dependency or a BOM, override it under "Security overrides" in
  `gradle/libs.versions.toml` and `build.gradle.kts`, with the vulnerability ID and a note to remove it once the BOM
  catches up. Add to `.trivyignore` only with a reason and a review date.

## Git and versioning

- Agents don't commit, push or open pull requests unless the user asks for it.
- Trunk-based: `main` is the only long-lived branch and is always deployable. Work happens on short-lived branches
  merged through pull requests with a merge commit.
- Branch names: `<type>/<short-description>`, for example `feat/newsletter-subscribe`.
- **Every commit** follows Conventional Commits, because merge commits keep every branch commit on `main`:
  `<type>(<scope>): <description>`, imperative and lower case, for example `feat(newsletter): add subscribe endpoint`.
  - Types: `feat`, `fix`, `perf`, `refactor`, `test`, `docs`, `build`, `ci`, `chore`, `style`.
  - Scopes: a module name (`auth`, `sharing`, ...) or `platform`, `architecture`, `build`, `ci`, `docker`, `deps`.
  - Mark breaking changes with `!`, for example `feat(sharing)!: ...`.
- The pull request title follows the same format and becomes the merge commit title.
- Pull request descriptions follow `.github/pull_request_template.md`. Fill in every section, including the impact on
  the API contract, Firestore data, configuration and security, and remove the options that don't apply.
- The version comes from Git tags (`vX.Y.Z`, SemVer). Never write a version number into the build files.

## Deployment

- Deployments happen only through GitHub Actions: `ci.yml` deploys `main` to staging, and the Release workflow
  (`release.yml`) deploys a release to production after an approval. Never deploy by hand or change a Cloud Run service
  in the console: the next deployment undoes it.
- Releases go only through the Release workflow, which works out the version and notes (`scripts/release.py`) and
  creates the tag. Never push a release tag by hand.
- Every publishing and deploying step checks the repository variable `DEPLOYMENTS_ENABLED`. Keep that true of new
  ones.
- Settings live in the GitHub environments' variables, secrets in each environment's secret file in Secret Manager
  (read with `SPRING_CONFIG_IMPORT`). A new setting the API needs goes in `scripts/deploy-cloud-run.sh` and the table
  in `docs/releases-and-deployments.md`.
- CI signs in to Google with Workload Identity Federation, never with a key. The repository and its workflow logs are
  public, and GitHub prints the deployment step's environment, every variable included: never print a secret, and
  never put a secret or personal value (such as an email address) in a GitHub variable. Those go in the environment's
  secret file.
