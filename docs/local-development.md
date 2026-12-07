# Local development

How to run the API on your machine, what it starts, and how local data is kept. If you haven't set up the project yet,
start with [Getting started](getting-started.md).

## Running the application

```bash
./gradlew bootRun
```

This starts the application with the `dev` profile. Through Spring Boot's Docker Compose support it also starts Redis
and the Firebase emulators (Auth and Firestore) from `compose.yaml`, connects to them, and stops them again when the
application stops. The first run builds the emulators' image from `docker/firebase-emulators`, which takes a minute or
two; later runs reuse it. The `dev` profile shows the Spring banner, readable coloured logs and full health details.

`bootRun` never rebuilds that image, so a change to `docker/firebase-emulators` (yours, or one merged from `main`)
only takes effect once the image is rebuilt. `./gradlew build` and `./gradlew integrationTest` rebuild it on their
way, because the tests use the same image; otherwise, rebuild it yourself:

```bash
docker compose build firebase
```

On a network with a TLS-inspecting proxy, this needs `EXTRA_CA_PEM` (see
[Behind a TLS-inspecting proxy](getting-started.md#behind-a-tls-inspecting-proxy)). The running emulators keep the old
image until they are started again: `bootRun` does that when they are stopped, and `docker compose up -d` does it when
they are running. Either way the data is saved first and loaded again.

```mermaid
flowchart LR
    run["./gradlew bootRun"] --> app["API on :8080<br/>(dev profile)"]
    run -. "starts and stops" .-> services
    subgraph services["compose.yaml"]
        redis[("Redis<br/>random host port")]
        emulator[("Firebase emulators<br/>Firestore :8085, Auth :9099<br/>UI :4000, data kept")]
    end
    app --> redis
    app --> emulator
```

Check that it is up:

```bash
curl localhost:8080/actuator/health
```

If port 8080 is already in use on your machine, set `PORT=8081` (or any free port) in `.env`. See
[Local settings](configuration.md#local-settings).

### Automatic restarts

Spring Boot DevTools restarts the application whenever compiled classes change. IntelliJ IDEA compiles where
`bootRun` looks when you build the project; from a terminal or VS Code, run this in a second window:

```bash
./gradlew classes --continuous
```

See [IDE setup](ide-setup.md) for each editor.

### Keeping the services running

To keep Redis and the emulator running between application restarts, start them yourself:

```bash
docker compose up -d
```

The application then uses them and leaves them running when it stops. Stop them with `docker compose down`.

### Using another Redis

To try the API against a different Redis, such as a hosted one, set `REDIS_URL` and leave Redis out of the Compose
services `bootRun` starts, in `.env` or in your shell:

```bash
REDIS_URL='rediss://default:<password>@<host>:6379' LOCAL_SERVICES=firebase ./gradlew bootRun
```

Both are needed: Spring Boot connects to the Compose Redis whenever it runs, whatever `REDIS_URL` says. If a Compose
Redis is still running from before, stop it first (`docker compose stop redis`). Keep a hosted Redis's password out
of `.env` and your shell history: set it for one run only.

Behind a TLS-inspecting proxy, a `rediss://` connection fails with `PKIX path building failed`: the application's
JVM doesn't use the truststore Gradle uses ([Behind a TLS-inspecting proxy](getting-started.md#behind-a-tls-inspecting-proxy)).
Pass it for that run with
`JAVA_TOOL_OPTIONS="-Djavax.net.ssl.trustStore=/path/to/truststore.p12 -Djavax.net.ssl.trustStorePassword=changeit"`.

## Trying requests

With the application running, call it with `curl`, Postman or any HTTP client. It listens on port 8080, or `PORT` from
`.env`. For example, the public newsletter sign-up:

```bash
curl -i -X POST localhost:8080/api/newsletter -H 'Content-Type: application/json' -d '{"email":"you@example.com"}'
```

It answers `200` with `{"status":"subscribed"}`. Every response also has an `X-Trace-Id` header, the ID to search for
in the logs and in [Jaeger](#viewing-traces). Error responses use the bodies listed in
[Errors](configuration.md#errors), for example `400 {"error":"Invalid request body."}` for `{"email":"nope"}`.

**Swagger UI** lists every endpoint with its request and response bodies and its errors, and can send requests:
open [localhost:8080/swagger-ui.html](http://localhost:8080/swagger-ui.html) (or your `PORT`) while `bootRun` is
running, pick an endpoint and choose **Try it out**. The description behind it is at `/v3/api-docs` (JSON) and
`/v3/api-docs.yaml`. Both exist only in the `dev` profile: deployed, those addresses answer `401` like any other closed
path. Postman can import the description too (**Import**, then the `/v3/api-docs` address or `docs/openapi.yaml`).

In Postman, choose the method, enter the address, and for a body pick **raw** and **JSON**: Postman then sets
`Content-Type: application/json` itself.

The web app's repository has a Postman collection of every endpoint (`docs/postman-collection.json`) with a `baseUrl`
variable. Point `baseUrl` at `http://localhost:3000` for the web app's own API or at `http://localhost:8080` for this
one, to compare the two answers to the same request. They use different data: the web app its configured Firebase
project, this API the local emulator.

### Signing in

Requests that change something need the CSRF token from the `XSRF-TOKEN` cookie in the `X-XSRF-TOKEN` header (see
[CSRF tokens](configuration.md#csrf-tokens)), and the session lives in cookies, so keep the cookies between requests.
With `curl`, a cookie jar does that:

```bash
# Any answer sets the CSRF cookie.
curl -s -c cookies.txt -o /dev/null localhost:8080/api/auth/me
TOKEN=$(awk '$6 == "XSRF-TOKEN" {print $7}' cookies.txt)

curl -i -b cookies.txt -c cookies.txt -H "X-XSRF-TOKEN: $TOKEN" -H 'Content-Type: application/json' \
  -d '{"displayName":"Jane","email":"jane@example.com","password":"secret123"}' localhost:8080/api/auth/sign-up

curl -i -b cookies.txt localhost:8080/api/auth/me
```

Accounts are created in the Auth emulator: see them, or add some, under **Authentication** in the
[Emulator UI](#looking-at-the-data). Nothing reaches a real Firebase project. The emulator sends no email: the link of
the verification email that signing up asks for is printed in its log instead (`docker compose logs firebase`), and
opening it marks the address as verified.

In Postman, send `GET /api/auth/me` first: Postman keeps the cookies it receives for `localhost`. Then add the header
`X-XSRF-TOKEN` with the value `{{xsrf}}` to requests that change something, and set the variable with this script on
the request's **Scripts**, **Pre-request** tab:

```javascript
pm.variables.set("xsrf", pm.cookies.get("XSRF-TOKEN"));
```

Signing in with Google needs a real Google OAuth client, since the Auth emulator can't stand in for Google's own
sign-in page. Without one, `/api/auth/google/start` sends you to `/sign-in?error=google_failed`. To try it, use a
client for local development whose redirect addresses include `http://localhost:3000/api/auth/google/callback`, run
the web app, and start the application with the client's settings:

```bash
GOOGLE_CLIENT_ID=... GOOGLE_CLIENT_SECRET=... ./gradlew bootRun
```

The client ID can also go in `.env` as `GOOGLE_CLIENT_ID`, but the secret only ever in your shell. Google sends you
back to `SITE_URL`, the web app by default. To try the API on its own, set `SITE_URL` to the API's own address (for
example `http://localhost:8080`, or your `PORT`) and register that callback address for the client too.

The account is still created in the Auth emulator, not in a real Firebase project. The integration tests don't need
to reach Google: they replace its token endpoint with a stand-in (`GoogleSignInIT`).

The local emulator starts without a template catalog, so `GET /api/templates` answers empty lists until you add it
with `scripts/seed-local-catalog.sh` (see [Template catalog](#template-catalog)).

Endpoints that aren't built yet answer `401`. To see what a request stored, read the emulator directly, as in
[Looking at the data](#looking-at-the-data).

## Viewing traces

Every local request is traced. To see the traces, start Jaeger, a trace viewer, from `compose.yaml` and run the
application with the address it receives traces on:

```bash
docker compose --profile tracing up -d
OTEL_EXPORTER_OTLP_ENDPOINT=http://localhost:4318 ./gradlew bootRun
```

Then open [localhost:16686](http://localhost:16686) and pick `dokiments-api`. Each request shows its steps: security
checks, Firestore calls, Redis commands and calls to external services, with how long each took. The `X-Trace-Id`
header of a response is the ID to search for. Jaeger keeps traces in memory only; stop it with
`docker compose --profile tracing stop`.

`JAEGER_UI_PORT` and `OTLP_PORT` in `.env` change its ports. The variable has to be set on the command line as above,
because Spring Boot reads OpenTelemetry settings only from real environment variables.

## Local data

The Firebase emulators are the local Firebase: the Firestore emulator is the database, and the Auth emulator holds
the accounts people sign up with. Nothing is read from or written to a real Firebase project. The application checks
this at start-up: in the `dev` profile it only runs against the emulator, with the `demo-dokiments` project.

### How it is kept

Data **is kept between restarts**, including stopping `bootRun`, `docker compose down` and restarting your computer.
The emulators only hold data in memory, so `docker/firebase-emulators/start.sh` saves the Firestore data and the Auth
accounts to a Docker volume: once a minute while they run (`FIRESTORE_SAVE_INTERVAL_SECONDS`), and once more when
they stop. On start, it loads the latest save, and keeps a copy of it as a backup.

How the containers start and stop depends on how you run things:

- **`./gradlew bootRun` alone:** Spring Boot runs `docker compose up` when the application starts, and
  `docker compose stop` when it stops normally (`Ctrl+C`). The emulator saves on the way down, and the containers
  are stopped, not removed. The next `bootRun` starts them again.
- **`docker compose up -d` first, then `bootRun`:** the application uses the running containers and leaves them
  running when it stops. Stop them yourself with `docker compose down`, which also saves.

If the application is killed rather than stopped (an IDE's force stop, a killed Gradle process), Spring Boot can't
stop the containers. They keep running with your data, and the next `bootRun` reuses them.

| You want to | Do this |
| --- | --- |
| Keep your data | Nothing: it is kept automatically |
| Start again with an empty database | `docker compose down --volumes` |
| See the saves | `docker compose exec firebase ls /data/exports` (the newest `FIRESTORE_KEEP_SAVES` are kept) |
| Undo a mistake, such as cleared accounts | Restore a backup: see [Undoing a mistake](#undoing-a-mistake) |
| See what the emulators did | `docker compose logs firebase` |

If the emulator is stopped abruptly (Docker force-quit, a crash, power loss), changes since the last save can be lost:
at most a minute with the default interval. Integration tests never use this data: they run against fresh emulators
of their own.

### Undoing a mistake

The saves only cover the last few minutes: by default a new one is written every minute and only the newest three are
kept. A mistake, such as **Clear all data** on the Emulator UI's Authentication page, reaches every save within minutes.
That button clears only the accounts, and leaves their profiles in Firestore without an account.

So each time the emulators start, the save they load is also kept as a backup. The newest five are kept by default
(`EMULATOR_KEEP_BACKUPS`), so you can go back to how the data was at any of the last five starts. Each backup is named
after when its data was saved, in UTC, such as `backup_20261114T091502123456789`.

To go back to a backup, stop the emulators first, so they don't save over it:

```bash
docker compose stop firebase
docker compose run --rm firebase backups
docker compose run --rm firebase restore backup_20261114T091502123456789
docker compose start firebase
```

`backups` lists them, newest first, and `restore` makes the chosen one the data the next start loads. The data it
replaces is backed up first, so a restore can be undone the same way. If `./gradlew bootRun` started the emulators,
stop it first; the next `bootRun` loads the restored data.

### Checking that data survives

1. Run `docker compose up -d`, then `./gradlew bootRun`, and write something, for example with the newsletter
   request in [Trying requests](#trying-requests).
2. In a second terminal, follow the emulators' log: `docker compose logs -f firebase`.
3. Stop the application (`Ctrl+C`), then run `docker compose down`. The log shows
   `[firebase-emulators] Stopping: saving the data first` and then `Saved and stopped`.
4. Run `docker compose up -d`. `docker compose logs firebase` now shows `Loading saved data from /data/exports/...`
   and `Ready: auth,firestore,ui`.
5. Read the data back (see [Looking at the data](#looking-at-the-data)): it is all there.

To see the limits: write something and immediately run `docker compose kill firebase`, which stops it without a
save. After `docker compose up -d`, that last change is gone, while anything older than the save interval is still
there. `docker compose down --volumes` instead deletes every save, and the next start reports
`No saved data yet, starting with an empty database`.

### Looking at the data

The **Emulator UI** at [localhost:4000](http://localhost:4000) (`EMULATOR_UI_PORT`) shows the local data while the
emulators run (`bootRun`, or `docker compose up -d`): **Firestore** to browse, edit and delete documents, with live
updates, and **Authentication** to see, add and remove accounts. It also lists the requests each emulator received.

The Firestore emulator also answers Firestore's REST API without any authentication, so `curl`, Postman or a browser
can read and change the local data directly. Every address starts with:

```text
http://localhost:8085/v1/projects/demo-dokiments/databases/(default)/documents
```

`8085` is the default `FIRESTORE_EMULATOR_PORT`. In Postman, save that address as a variable, for example `fs`, so
that `{{fs}}/newsletter` lists the newsletter collection.

| To | Request |
| --- | --- |
| List the collections | `POST {{fs}}:listCollectionIds` with the JSON body `{}` and the header `Authorization: Bearer owner` |
| List the documents in a collection | `GET {{fs}}/newsletter` |
| Read one document | `GET {{fs}}/newsletter/<document ID>` (the last part of a document's `name`) |
| Find documents by a field | `POST {{fs}}:runQuery` with a query, as below |
| Delete one document | `DELETE {{fs}}/newsletter/<document ID>` |
| Empty the whole local database | `DELETE http://localhost:8085/emulator/v1/projects/demo-dokiments/databases/(default)/documents` |

Listing collections is an administrator operation: `Bearer owner` is the emulator's built-in administrator token,
which only the emulator accepts. The last row is an emulator-only address, so it can't reach a real project either.

A query for the subscription with a given address:

```json
{
  "structuredQuery": {
    "from": [{ "collectionId": "newsletter" }],
    "where": {
      "fieldFilter": {
        "field": { "fieldPath": "email" },
        "op": "EQUAL",
        "value": { "stringValue": "you@example.com" }
      }
    }
  }
}
```

A query answers with a list of matches; when nothing matches, the list holds only a `readTime`.

In the answers, every value is wrapped in its type, such as `"email": { "stringValue": "you@example.com" }` or
`"createdAt": { "timestampValue": "2026-11-10T16:58:31.417090Z" }`. Long lists come in pages: when an answer has a
`nextPageToken`, add `?pageToken=<token>` for the next page.

From a terminal, this lists a collection with the values unwrapped:

```bash
curl -s "localhost:8085/v1/projects/demo-dokiments/databases/(default)/documents/newsletter" | python3 -c "import json,sys; [print(d['name'].rsplit('/',1)[1][:12], {k:list(v.values())[0] for k,v in d['fields'].items()}) for d in json.load(sys.stdin).get('documents',[])]"
```

### Template catalog

The templates the web app offers live in Firestore, in the `templateStyles` and `templates` collections, which the
local emulator starts without. Fill them, with the emulators running (`./gradlew bootRun`, or `docker compose up -d`):

```bash
scripts/seed-local-catalog.sh
```

It writes the 4 styles and 60 templates the web app offers (every style with every document type, such as
`classic-invoice`), in the shape and order they have in production. They are kept with the rest of the local data.
Running it again writes the same documents again and undoes local changes to them; other data is left alone.

The catalog comes from `scripts/local-catalog.json`: each style, and each document type with its form fields, once.
When the web app's catalog changes, update that file to match. To change the local catalog by hand, edit the
documents on the Emulator UI's **Firestore** page:

| Collection, document ID | Fields |
| --- | --- |
| `templateStyles/classic` | `name` (text), `description` (text), `tier` (`free`, `silver` or `gold`), `sortOrder` (number), `isActive` (`true`) |
| `templates/classic-invoice` | `name`, `description`, `documentType` (such as `invoice`), `styleId` (`classic`), `tier`, `sortOrder`, `isActive` (`true`), and `fields`, a list of maps with `key`, `label`, `type` (`text`, `textarea`, `date` or `number`) and an optional `placeholder` |

Only entries with `isActive` set to `true` are shown, and a template only when its style is shown too. Locally the
catalog is read on every request, so a change shows at once; deployed, it is reused for five minutes
(`dokiments.templates.catalog-cache-time`).

## Running the API as a container

To run the API itself as a Docker container, the way it runs when deployed:

```bash
docker compose --profile full up --build
```

The container uses the `prod` profile, so logs are JSON. It talks to the Compose emulator, never to a real Firestore.
`API_PORT` in `.env` changes the host port (default 8080).

| Command | Starts |
| --- | --- |
| `docker compose up` | Redis and the Firebase emulators |
| `docker compose --profile full up --build` | Redis, the emulator and the API container |
| `docker compose --profile tracing up -d` | Jaeger, for viewing traces (see [Viewing traces](#viewing-traces)) |
| `./gradlew bootRun` | Redis and the emulator (automatically), and the API from your code |

## Docker image

```bash
docker build -t dokiments-api .
```

The image runs as a non-root user with the `prod` profile and sizes the JVM heap from the container's memory limit.
The jar is split into layers, so a code change only rebuilds the small application layer. While building, the
Gradle distribution and every dependency are downloaded in a layer of their own (`./gradlew downloadDependencies`),
before the code is copied in: Docker reuses it until the build definition changes, so rebuilding after a code change
only compiles.

On a network with a TLS-inspecting proxy, the build can't download dependencies until it trusts the proxy's root
certificate. Pass it as a build secret; it is only used during the build and isn't stored in the image:

```bash
docker build -t dokiments-api --secret id=extra_ca,src=/path/to/proxy-root-ca.pem .
```

With Docker Compose, pass the certificate's contents instead:

```bash
EXTRA_CA_PEM="$(cat /path/to/proxy-root-ca.pem)" docker compose --profile full up --build
```
