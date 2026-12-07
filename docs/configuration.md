# Configuration

All configuration comes from environment variables, so the same image runs on any container platform. Secrets can
come from a mounted file instead (see [Secrets in a file](#secrets-in-a-file)). Locally, a `.env` file covers what
you'd want to change (see [Local settings](#local-settings)).

## Environment variables

| Variable | Required | Description |
| --- | --- | --- |
| `REDIS_URL` | Yes, outside `dev` | Redis connection, for example `redis://host:6379` or `rediss://user:password@host:6379` for TLS. The application refuses to start without it. In `dev` it defaults to the Compose service, which wins while it runs (see [Using another Redis](local-development.md#using-another-redis)). |
| `PORT` | No | HTTP port. Defaults to `8080`. |
| `FIREBASE_API_KEY` | Yes, outside `dev` | The Firebase project's Web API key, for signing up and in. Without it (and without the Auth emulator) the application refuses to start. |
| `FIREBASE_AUTH_EMULATOR_HOST` | No | `host:port` of the Firebase Auth emulator to use instead of the real Firebase Auth. Only allowed with a `demo-` project ID, and required wherever the Firestore emulator is used. In `dev` it is the Compose emulator. |
| `FIREBASE_PROJECT_ID` | Yes, outside `dev` | Firebase project holding the Firestore database. In `dev` and tests it is `demo-dokiments` on the emulator. |
| `FIRESTORE_EMULATOR_HOST` | No | `host:port` of a Firestore emulator to use instead of the real Firestore. Only allowed with a `demo-` project ID. |
| `GOOGLE_APPLICATION_CREDENTIALS` | Outside Google Cloud | Path to service account credentials for Firestore. On Cloud Run, the attached service account is used instead, so no file is needed. |
| `GOOGLE_CLIENT_ID` | No | OAuth client ID for signing in with Google, from the Google Cloud console. Without it (or without the secret), Google sign-in sends people back to `/sign-in?error=google_failed`. See [Google sign-in](#google-sign-in). |
| `GOOGLE_CLIENT_SECRET` | No | That OAuth client's secret. Locally, set it in your shell for one run, never in `.env`. |
| `RESEND_API_KEY` | No | Resend API key for sending email: a send-only key limited to the sending domain. Without it, nothing is sent. Locally, set it in your shell for one run, never in `.env`. |
| `EMAIL_FROM` | No | Sender, as `Name <address>` on the domain verified in Resend. Defaults to `Dokiments <notifications@mail.dokiments.com>`. |
| `EMAIL_REPLY_TO` | No | Where replies go, such as a support inbox. The sending domain can't receive mail. |
| `EMAIL_ALLOW_LIST` | No | Comma-separated addresses. When set, only they receive email: for staging. Leave it unset in production. |
| `SITE_URL` | No | The web app's address, for links in emails. Defaults to `https://dokiments.com`, and to `http://localhost:3000` in `dev`. |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | No | OpenTelemetry collector for traces (and metrics, see below), for example `http://collector:4318`. Without it, nothing is exported. See [Observability](#observability). |
| `OTEL_METRICS_EXPORTER` | No | `otlp` to export metrics too. Off by default. |
| `OTEL_TRACES_SAMPLER_ARG` | No | Share of requests whose trace is kept, from `0` to `1`. Defaults to `0.1`, and `1` in `dev`. |
| `SPRING_PROFILES_ACTIVE` | No | `prod` in the Docker image, `dev` for `bootRun`. |
| `SPRING_CONFIG_IMPORT` | No | `file:/path/to/file.properties` reads settings from a mounted file, for secrets. See [Secrets in a file](#secrets-in-a-file). |
| `DOCUMENT_SHARING_ENABLED` | No | `true` turns on sharing documents for signature. Off by default; while off, the sharing endpoints answer `404`. |
| `TIER_LOCKS_ENABLED` | No | `false` lets every plan use every template. On by default. The limit on how many templates a free account may save applies either way. |
| `ASYNC_INLINE` | No | `true` runs `@Async` listeners (the emails after sharing and signing) on the request's thread, before it answers, instead of on a thread of their own afterwards. For platforms that only give an instance CPU while it answers a request, such as Cloud Run with request-based billing, where work left running after the answer stalls. Those requests then wait for the email. Off by default. |

### Secrets in a file

Where a platform mounts secrets as a file rather than passing them as variables, put them in a properties file whose
keys are the variables' names, and point `SPRING_CONFIG_IMPORT` at it:

```properties
REDIS_URL=rediss://default:<password>@<host>:6379
FIREBASE_API_KEY=<key>
GOOGLE_CLIENT_SECRET=<secret>
RESEND_API_KEY=re_<key>
```

```bash
SPRING_CONFIG_IMPORT=file:/secrets/dokiments-api.properties
```

Spring Boot reads the file at start-up, and each value applies as if its variable were set. With `file:`, a file that
isn't there stops the application from starting; `optional:file:` would ignore it. Any other setting can go in the file
too, keyed the same way, which is where personal values such as an `EMAIL_ALLOW_LIST` with real addresses belong when
the other settings would be shown somewhere public. A variable that is really set still wins over the file. One line per
value, without quotes; a backslash must be doubled. `SecretsFileTest` checks this.

## Profiles

| Profile | Used by | File |
| --- | --- | --- |
| none | Base settings, always loaded | `src/main/resources/application.yml`: production-safe defaults |
| `dev` | `./gradlew bootRun` | `application-dev.yml`: local conveniences (readable logs, local services, the emulator) |
| `prod` | The Docker image | `application-prod.yml`: only what differs in production |
| `test` | Integration tests | `src/test/resources/application-test.yml` |

Running without a profile is never less safe than `prod`: anything that loosens a setting belongs in `dev`.

## Start-up checks

The application checks its Firestore settings at start-up and refuses to start with a combination that could reach
the wrong database:

- the emulator only runs with a `demo-` project ID, a prefix no real project can have;
- a `demo-` project ID needs the emulator;
- in `dev` and tests the emulator is required, so a laptop can never read or write real data.

Required settings, such as `REDIS_URL` and `FIREBASE_PROJECT_ID`, have no default outside `dev`, so a misconfigured
deployment stops at start-up with a message naming the missing setting.

## Calls to external services

Every call to an external service (Firebase Auth, Google sign-in, Resend) follows the same rules, set in
`platform.http`:

- A connection must be set up within 2 seconds. One attempt may take 3 seconds for a `GET` or `HEAD` and 5 seconds for
  other requests, including reading the whole response. A call never takes more than 8 seconds in total.
- A request is only sent again when that is certainly safe: when it never left the application (the address couldn't
  be resolved, the connection was refused or couldn't be set up in time), up to 3 attempts, or once when a `GET` or
  `HEAD` timed out. A request that may have reached the service, such as a timed-out `POST`, is never sent twice.
  The waits between attempts start at 150 ms and triple each time, give or take a random quarter.
- A service that can't be reached, is failing (`5xx`) or asks us to slow down (`429`) is answered with `503`, so the
  web app knows to try again.

The defaults rarely need changing, and aren't in `.env.example`. If they must, they are settings under
`dokiments.http` (for example `DOKIMENTS_HTTP_TOTAL_TIMEOUT=10s`), described in `HttpClientProperties`.

## Email

Email is sent through [Resend](https://resend.com). Who receives it depends on the settings:

| Mode | When | Who receives email |
| --- | --- | --- |
| Off | No `RESEND_API_KEY` | Nobody. The application works normally, and logs that the email wasn't sent. |
| Restricted | A key and `EMAIL_ALLOW_LIST`, or a key in `dev` and tests | Only the addresses on `EMAIL_ALLOW_LIST`. In `dev` and tests an empty list means nobody, so trying something out can never email a real user. |
| On | A key, no allow list, outside `dev` and tests | Everyone. Production only. |

The start-up log says which mode applies. Logs never show full addresses (`j***@example.com`). Resend's test
address `delivered@resend.dev` is always safe to send to.

Locally, without a key, the text of every email that would have been sent is written to the log, so you can check
it. To send real emails to yourself, add your address to `EMAIL_ALLOW_LIST` in `.env` and run with the key:

```bash
RESEND_API_KEY=re_... ./gradlew bootRun
```

Use the key for staging and local use, never the production one. See [Testing and quality](testing-and-quality.md)
for how emails are tested, and `src/main/resources/email/` for the templates.

## Observability

Logs are written to standard output, one JSON object per line in Elastic Common Schema (`log.level`, `message`,
`log.logger` and so on). Each line also has a top-level `severity` (`DEBUG`, `INFO`, `WARNING` or `ERROR`), the field
Google Cloud Logging reads the level from; other platforms ignore it (`platform.observability.CloudLoggingSeverity`).

Every request gets a trace. Its ID is in every log line written while handling it (`trace.id` in the JSON logs) and
in the `X-Trace-Id` response header, so a problem someone reports from their browser leads straight to the request's
logs. A request that arrives with a W3C `traceparent` header, for example from the platform's load balancer,
continues that trace. Firestore calls, Redis commands and calls to external services appear inside the request's
trace. Health checks (`/actuator/**`) aren't traced.

Traces and metrics are exported with OTLP, the OpenTelemetry protocol, so they work with any backend that has an
OpenTelemetry collector or accepts OTLP directly. They are configured with the standard OpenTelemetry variables:

| Variable | Effect |
| --- | --- |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | Where to send them, such as a collector running next to the container. Traces are exported once this is set. |
| `OTEL_METRICS_EXPORTER=otlp` | Exports metrics too, every minute. Off by default, because without a collector each attempt would fail and log a warning. |
| `OTEL_TRACES_SAMPLER_ARG` | The share of traces kept: `0.1` (one in ten) by default. The trace ID exists for every request either way. |
| `OTEL_SERVICE_NAME`, `OTEL_RESOURCE_ATTRIBUTES` | How the service appears in the backend. Defaults to `dokiments-api`. |
| `OTEL_SDK_DISABLED=true` | Switches OpenTelemetry off completely. |

These must be real environment variables: Spring Boot doesn't read them from `.env`.

Besides Spring Boot's own metrics (requests, JVM, Redis, HTTP clients), the application records `dokiments.emails`:
emails by `template` and `result` (`sent`, `disabled`, `blocked`, `invalid_recipient` or `provider_error`).

To view traces locally, see [Viewing traces](local-development.md#viewing-traces).

## Sessions

Signing up or in starts a session, kept in Redis behind two cookies:

| Cookie | Readable by JavaScript | Holds |
| --- | --- | --- |
| `dokiments-session` | No (HttpOnly) | The session's ID. The Firebase tokens stay on the server. |
| `dokiments-session-expiry` | Yes | When the session ends, in milliseconds since 1970, so the web app can schedule its sign-out. It decides nothing. |

Both are `SameSite=Lax` and, outside `dev`, `Secure`. A session lasts one day from sign-in, however much it is used:
refreshing the Firebase ID token (about hourly, just before it runs out) never extends it. A session past its end,
or whose refresh Firebase refuses, is signed out, and the next request answers `401`. When Firebase can't be reached
during a refresh, the request answers `503` and the session is kept.

When Redis doesn't answer within 2 seconds (3 to connect), the request answers `503`, like any external service that
can't be reached, instead of waiting: every request with a session cookie reads Redis. So does a hosted Redis that
refuses commands, for example past its plan's monthly limit. The Google sign-in routes redirect to
`/sign-in?error=google_failed` instead, as for any failure there (`platform.web.RedisOutage`).

### Google sign-in

Signing in with Google takes two requests from the browser, both plain page loads rather than calls from JavaScript:

1. `GET /api/auth/google/start?next=/some/page` redirects to Google. It sets the HttpOnly `dokiments-oauth-state`
   cookie (`Path=/api/auth/google`, ten minutes) holding a random value that Google returns with the person. Where to
   land afterwards, and any promo code typed on the sign-in page, are kept in Redis under that value, also for ten
   minutes, and can be used once.
2. Google sends the browser to `GET /api/auth/google/callback`. When the returned value matches the cookie, the
   application exchanges Google's code for a Google ID token, signs in to Firebase with it and starts a session, as
   signing in does. It then redirects to the page asked for: only a path on this site, otherwise `/dashboard`.

Anything that goes wrong (cancelled at Google, an expired or reused sign-in, a refused code, Firebase unreachable)
redirects to `/sign-in?error=google_failed`, which the web app explains. The first Google sign-in creates the account;
one with the address of an existing password account signs in to that account and marks it as linked to Google.
Firebase then trusts Google for that address, so an unverified password on it stops working.

Google only sends people back to addresses registered for the OAuth client. Register
`<SITE_URL>/api/auth/google/callback` for each environment, for example
`https://dokiments.com/api/auth/google/callback`, and `http://localhost:3000/api/auth/google/callback` for local use
through the web app.

### CSRF tokens

Every request that changes something (`POST`, `PUT`, `PATCH`, `DELETE`), signing in and up included, must carry a CSRF
token. The token comes in the readable `XSRF-TOKEN` cookie, set on any response, and goes back in the `X-XSRF-TOKEN`
header. Without it the answer is `403 {"error":"Forbidden."}`. The newsletter sign-up is the only exception: it uses
no session, so there is nothing to forge.

The web app reads that cookie and sends the header on every such request. Swagger UI does the same in `dev`; for
`curl` and Postman, see [Trying requests](local-development.md#trying-requests).

## Local settings

For local development, put your own values in a `.env` file in the project folder. Start from the example, which lists
every setting with its default:

```bash
cp .env.example .env
```

`.env` is git-ignored, so it stays on your machine. Docker Compose reads it automatically, and so does the `dev`
profile, so one file covers `./gradlew bootRun`, `docker compose up` and `docker compose --profile full up`. A value
set as a real environment variable, such as `PORT=8090 ./gradlew bootRun`, still wins over the file.

| Setting | Default | What it changes |
| --- | --- | --- |
| `PORT` | `8080` | Port of the API when running `./gradlew bootRun` |
| `API_PORT` | `8080` | Host port of the API container (`--profile full`) |
| `FIRESTORE_EMULATOR_PORT` | `8085` | Port of the Firestore emulator |
| `AUTH_EMULATOR_PORT` | `9099` | Port of the Auth emulator |
| `EMULATOR_UI_PORT` | `4000` | Port of the Emulator UI, to browse local data |
| `FIRESTORE_WEBSOCKET_PORT` | `9150` | Live updates on the Emulator UI's Firestore page |
| `EMULATOR_LOGS_PORT` | `4500` | The log stream on the Emulator UI's Logs page |
| `FIRESTORE_SAVE_INTERVAL_SECONDS` | `60` | How often the emulator saves local data |
| `FIRESTORE_KEEP_SAVES` | `3` | How many emulator saves are kept (at least 1) |
| `EMULATOR_KEEP_BACKUPS` | `5` | How many backups of the emulator data are kept, one from each start (at least 1; see [Undoing a mistake](local-development.md#undoing-a-mistake)) |
| `REDIS_URL` | not set | Use a different Redis instead of the one Docker Compose starts. Needs `LOCAL_SERVICES=firebase` too (see [Using another Redis](local-development.md#using-another-redis)) |
| `LOCAL_SERVICES` | all | The Docker Compose services `bootRun` starts, for example `firebase` to leave Redis out |
| `SITE_URL` | `http://localhost:3000` | The web app, for links in emails |
| `EMAIL_ALLOW_LIST` | not set | The only addresses that receive email locally (see [Email](#email)) |
| `GOOGLE_CLIENT_ID` | not set | The OAuth client for Google sign-in locally; its secret goes in your shell (see [Google sign-in](#google-sign-in)) |
| `ASYNC_INLINE` | `false` | `true` sends the emails after sharing and signing before answering, as on Cloud Run |
| `JAEGER_UI_PORT` | `16686` | Host port of the Jaeger trace viewer |
| `OTLP_PORT` | `4318` | Host port Jaeger receives traces on |

Write one `KEY=value` per line, without quotes and without comments on the same line: both Docker Compose and Spring
Boot read the file. Don't put secrets in it. Deployed containers never read `.env`; they get their settings from the
platform.

When adding a setting, add it to `.env.example` and to the table above.

## Endpoints

| Path | Access | Purpose |
| --- | --- | --- |
| `/actuator/health` | Public | Overall health, including Redis and Firestore. Also `/actuator/health/liveness` and `/actuator/health/readiness` for container probes. |
| `/actuator/info` | Public | Version, Git commit and Java version |
| `POST /api/newsletter` | Public | Newsletter sign-up from the website |
| `POST /api/auth/sign-up`, `POST /api/auth/sign-in`, `POST /api/auth/sign-out` | Public, CSRF token | Signing up, in and out (see [Sessions](#sessions)). A `promoCode` given with signing up or in is redeemed once the account is proven, and the answer's `promo` says what happened (`applied`, `already_redeemed`, `invalid` or `failed`); it never fails the sign-in. |
| `GET /api/auth/google/start`, `GET /api/auth/google/callback` | Public | Signing in with Google (see [Google sign-in](#google-sign-in)). A `promoCode` given at the start is redeemed at the callback, and the landing page gets `?promo=` with what happened. |
| `GET /api/auth/me` | Public | The signed-in user, or `401` with the body `null` |
| `POST /api/auth/forgot-password` | Public, CSRF token | Sends a password reset link |
| `POST /api/auth/update-password`, `reauthenticate`, `update-profile`, `send-verification`, `refresh-verification` (all under `/api/auth/`) | Signed in, CSRF token | Changes to one's own account |
| `GET /api/clients`, `POST /api/clients` | Signed in (CSRF token to add) | The user's clients: list, newest first, and add |
| `PATCH /api/clients/{clientId}`, `DELETE /api/clients/{clientId}` | Signed in, CSRF token | Change some of a client's details, or remove it (`204` also when it isn't there) |
| `GET /api/templates`, `GET /api/templates/{id}` | Signed in | The template catalog, optionally by `styleId` or `tier`, and one template |
| `GET /api/saved-templates`, `POST /api/saved-templates`, `DELETE /api/saved-templates/{templateId}` | Signed in (CSRF token to change) | The user's saved templates: list, save (within the plan; at most two for a free account) and remove |
| `GET /api/documents`, `POST /api/documents` | Signed in (CSRF token to make one) | The user's documents, optionally by `templateId`, and making one from a template |
| `GET /api/documents/{id}`, `PATCH /api/documents/{id}`, `DELETE /api/documents/{id}` | Signed in (CSRF token to change) | One document: read, change its name or values, remove (`204` also when it isn't there) |
| `POST /api/documents/{id}/duplicate` | Signed in, CSRF token | A copy of one of the user's documents, with the name and values sent and the source's template copy |
| `POST /api/feedback` | Signed in, CSRF token | Feedback or a problem report, at most once a minute per account (`429` otherwise). Read by an administrator in Firestore (`feedback`); there is no endpoint to read it. |
| `GET /api/promo-redemptions`, `POST /api/promo-redemptions` | Signed in (CSRF token to redeem) | The promo codes the account has redeemed, and redeeming one, at most once per account (`409` again, `400 Invalid promo code.` for a wrong one) |
| `GET /api/notifications`, `POST /api/notifications/read` | Signed in (CSRF token to mark read) | The notifications of the last 14 days, worked out when asked for (templates newly added to the catalog, and, with `DOCUMENT_SHARING_ENABLED`, documents shared with the user and signatures on theirs), and marking them all read |
| `POST /api/documents/{id}/share`, `POST /api/documents/shared/{id}/revoke` | Signed in, CSRF token, `DOCUMENT_SHARING_ENABLED` | Sharing a copy of a document with one person (for their signature when its template has a recipient signature, to view otherwise), and taking it back |
| `GET /api/documents/shared` (`?by=me` for one's own), `GET /api/documents/share-recipients` | Signed in, `DOCUMENT_SHARING_ENABLED` | The copies shared with the user (for a verified address, or an account an invitation link linked) or by them, and everyone they have shared with |
| `GET /api/documents/shared/{id}`, `POST /api/documents/shared/{id}/sign` | Signed in (CSRF token to sign), `DOCUMENT_SHARING_ENABLED` | Opening a copy as its owner or recipient (a recipient's first opening is noted for the owner), and signing it with a typed name, which locks it and emails the owner afterwards |
| `GET /api/shared-invites/{token}` | Public, `DOCUMENT_SHARING_ENABLED` | What an invitation link from the share email leads to (`valid`, `expired` after 14 days, or `invalid`), never cached |
| `POST /api/shared-invites/{token}/accept` | Signed in, CSRF token, `DOCUMENT_SHARING_ENABLED` | Links the account under the invited address to the shared copy, without needing a verified address |
| `/swagger-ui.html`, `/v3/api-docs` | `dev` only | Swagger UI and the API description. Elsewhere they don't exist and answer `401`. |
| Everything else | Denied (`401`) | Opened explicitly as features are added |

## Errors

Every error response has the same body, `{ "error": "<message safe to show the user>" }`, with the status codes and
wording the web app already expects:

| Status | When | Message |
| --- | --- | --- |
| `400` | The body isn't valid JSON, or is missing | `Request body must be valid JSON.` |
| `400` | The body doesn't match what the endpoint expects | `Invalid request body.` |
| `400` | A query parameter is missing or invalid | `Invalid query parameters.` |
| `401` | Not signed in, or the session has ended | `Unauthorised.` |
| `403` | Signed in, but not allowed to do this | Specific reason, or `Forbidden.` |
| `404` | Doesn't exist, or belongs to someone else | Specific, such as `Document not found.`, or `Not found.` |
| `409` | Clashes with the current state | Specific, such as `This document is not shared with anyone.` |
| `410` | It existed, but no longer works, such as an invitation link older than 14 days | Specific, such as `This invitation has expired.` |
| `429` | Too many attempts in a short time, for example verification emails | Specific, such as `Too many attempts. Please try again later.` |
| `503` | An external service couldn't be reached | `Couldn't reach an external service. Please try again in a moment.` |
| `500` | Anything unexpected | `Something went wrong. Please try again.` |

What exactly was wrong (which field failed validation, the underlying exception) is logged, never returned.

A few errors the web app handles in code rather than by showing the message also carry a `code`. So far there is one:
`403 {"code":"REAUTH_REQUIRED","error":"..."}` when a password change needs the current password first
(`/api/auth/reauthenticate`).

One error carries an extra field the web app shows: accepting an invitation under another address answers
`403 {"error":"This invitation was sent to a different email address.","invitedEmail":"j***@example.com"}`, with the
invited address masked.
