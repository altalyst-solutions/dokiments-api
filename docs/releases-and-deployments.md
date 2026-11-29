# Releases and deployments

The API runs as its Docker image on Google Cloud Run, in two environments: **staging**, which every commit on `main`
reaches by itself, and **production**, which only gets what is released. Sessions are kept in a hosted Redis, and the
data in the environment's Firebase project. Deployments happen only through GitHub Actions; nothing is deployed by
hand.

```mermaid
flowchart LR
    merge["Merge to main"] --> ci["CI: build and test,<br/>image build, scan, push"]
    ci --> staging["Deploy to staging"]
    button["Release button"] --> prepare["Prepare: version, notes,<br/>tag, draft release"]
    prepare --> approve["Approval"]
    approve --> production["Build, scan, push,<br/>deploy to production"]
    production --> publish["Publish the release"]
```

## Switching deployments on

The repository variable `DEPLOYMENTS_ENABLED` switches all of it on. Until it is `true`, CI tests, builds and scans as
for a pull request and publishes nothing, the Release workflow refuses to start, and the weekly security scan rebuilds
`main` instead of scanning what production runs. Setting it back to `false` pauses deployments; the services keep
running what they run.

## Environments

| | Staging | Production |
| --- | --- | --- |
| Deployed | On every push to `main`, by CI | By the Release workflow, after an approval |
| GitHub environment | `staging`, which only `main` may use | `production`, which needs a reviewer's approval and only `main` may use |
| Settings | The environment's variables | The environment's variables |

Both run the image with the `prod` profile. They differ only in their settings: their own service, Firebase project,
Redis, secret file and limits.

## From a merge to staging

On a push to `main`, CI ([`ci.yml`](../.github/workflows/ci.yml)) runs the same checks as for a pull request, then:

1. **Docker image** pushes the image it has just scanned, as `<registry>/dokiments-api:sha-<commit>`.
2. **Deploy to staging** starts once the tests have passed too, and deploys that image by its digest.

Deployments to staging run one at a time. When CI cancels a run for a newer push, traffic stays where it was and the
newer run deploys.

## Releasing to production

1. Check the commit on staging.
2. On GitHub, open the repository's **Actions** tab, then **Release**, and choose **Run workflow** on `main`. Leave
   the version empty to have it worked out, or give one as `X.Y.Z`.
3. The **Prepare** job checks that CI passed for the commit, works out the version and writes the release notes
   ([`scripts/release.py`](../scripts/release.py)), then creates the tag `vX.Y.Z` and a draft GitHub Release. Read the
   notes on the run's summary page or in the draft.
4. Approve the **Deploy to production** job on the run's page. It builds the image from the tag, so `/actuator/info`
   shows the release's version, scans it, publishes it as `<registry>/dokiments-api:vX.Y.Z` and deploys it.
5. **Publish** turns the draft into the published release.

If the deployment fails, production keeps running the previous release and the draft stays a draft: re-run the failed
job, or delete the draft and its tag. Tags are only created by this workflow; pushing one by hand starts nothing.

### The version

The script reads the titles of the merge commits on `main` since the last tag, one per pull request, which follow
Conventional Commits:

| Merged since the last release | From 1.0.0 on | Before 1.0.0 |
| --- | --- | --- |
| A breaking change (`!` before the colon) | Major: 1.4.2 to 2.0.0 | Minor: 0.3.1 to 0.4.0 |
| At least one `feat` | Minor: 1.4.2 to 1.5.0 | Minor |
| Anything else | Patch: 1.4.2 to 1.4.3 | Patch |

The first release is 0.1.0. A version given to the workflow wins, as long as it is higher than the last release. With
nothing merged since the last release, there is nothing to release and the workflow stops.

### The release notes

One line per pull request, with its number, under "Breaking changes", "Features", "Fixes", "Performance",
"Dependencies" (`build(deps)` and other `deps` changes) or "Other changes". Empty sections are left out. A title that
isn't a Conventional Commit lands under "Other changes". The GitHub Release is the changelog: there is no changelog
file in the repository.

To see what the next release would be, run the script locally; it only reads the repository:

```bash
scripts/release.py --notes /tmp/notes.md
```

## What a deployment does

[`scripts/deploy-cloud-run.sh`](../scripts/deploy-cloud-run.sh), used by both environments:

1. Creates a new Cloud Run revision with the image and every setting, without traffic, tagged `candidate`, which gives
   it its own address.
2. Calls `/actuator/health` on that address. The first call starts the revision's first instance. Health answers `UP`
   only when Redis and Firestore answer too.
3. Moves all traffic to the new revision once it is healthy. If it never is, the job fails and traffic stays on the
   previous revision.

Every setting is passed on every deployment, so a service always matches its GitHub environment. A change made in the
Cloud Run console is undone by the next deployment: change the GitHub variable instead.

The settings Cloud Run gets, beyond the environment's variables:

- `SPRING_CONFIG_IMPORT=file:/secrets/dokiments-api.properties`: the secrets come from a file mounted from Google
  Secret Manager (see [Secrets in a file](configuration.md#secrets-in-a-file)).
- `ASYNC_INLINE=true`: an instance only has CPU while it answers a request, so the emails after sharing and signing
  are sent before answering (see [Configuration](configuration.md)).
- One CPU and 1 GiB per instance, no instances while idle, and at most `MAX_INSTANCES`.

## Settings

GitHub's Settings, Secrets and variables, Actions. Nothing there is secret or personal: CI signs in to Google without
keys, and the secrets live in each environment's secret file. The repository and its workflow logs are public, and
the deployment step receives every variable as `VARS_JSON`, which GitHub prints in the step's log. So a variable
holds only names, IDs and switches. Anything secret or personal, such as staging's `EMAIL_ALLOW_LIST` with real
addresses, goes into the environment's secret file instead: the API reads it there like any other setting (see
[Secrets in a file](configuration.md#secrets-in-a-file)).

| Variable | Where | What it is |
| --- | --- | --- |
| `DEPLOYMENTS_ENABLED` | Repository | `true` switches deployments on |
| `GCP_PROJECT`, `GCP_REGION` | Repository | The Google Cloud project and region of both services and the image registry |
| `GCP_REPOSITORY` | Repository | The image registry's repository |
| `GCP_WORKLOAD_IDENTITY_PROVIDER` | Repository | The identity provider that lets GitHub Actions sign in to Google |
| `GCP_IMAGE_PUBLISHER` | Repository | The service account CI publishes images as |
| `CLOUD_RUN_SERVICE` | Environment | The Cloud Run service |
| `DEPLOY_SERVICE_ACCOUNT` | Environment | The service account the environment's deployment runs as |
| `RUNTIME_SERVICE_ACCOUNT` | Environment | The service account the API runs as, with access to the environment's Firestore |
| `CONFIG_SECRET` | Environment | The Secret Manager secret holding the environment's secret file |
| `MAX_INSTANCES` | Environment | At most this many instances |
| `FIREBASE_PROJECT_ID`, `SITE_URL` | Environment | As in [Configuration](configuration.md) |
| `GOOGLE_CLIENT_ID`, `EMAIL_FROM`, `EMAIL_REPLY_TO`, `DOCUMENT_SHARING_ENABLED`, `TIER_LOCKS_ENABLED` | Environment | As in [Configuration](configuration.md). Left out of the deployment when not set, so the API's defaults apply |

`EMAIL_ALLOW_LIST` can still be passed as a variable, but it holds email addresses, so keep it in the secret file.

The production security scan reads production's service as `dokiments-api`, a fixed name in
[`security-scan.yml`](../.github/workflows/security-scan.yml).

### Changing a setting

Change the variable, then deploy again: for staging, re-run the latest `main` CI run's "Deploy to staging" job; for
production, re-run the latest Release run's "Deploy to production" job. A new setting goes in
`scripts/deploy-cloud-run.sh`, which lists what it passes on, and in the table above.

### Changing a secret

Add a new version of the environment's secret in Secret Manager, with every line of the file, then deploy again so new
instances read it, and destroy the old version.

## Rolling back

Move the traffic back to the previous revision:

```bash
gcloud run revisions list --service=<service> --region=<region>
```

```bash
gcloud run services update-traffic <service> --region=<region> --to-revisions=<revision>=100
```

The next deployment moves the traffic to its own revision again, so fix forward or revert on `main` before the next
release.

## How CI signs in to Google

No Google key is stored in GitHub. A job asks GitHub for a short-lived token that names the repository and the branch
or environment it runs in, and Google's Workload Identity Federation exchanges it for a token of one service account,
valid for about an hour:

| Service account | Used by | Allowed to |
| --- | --- | --- |
| Image publisher (`GCP_IMAGE_PUBLISHER`) | CI on `main`, the weekly security scan | Push images, read which image production runs |
| Staging deployer | Deploy to staging, in the `staging` environment | Deploy the staging service only |
| Production deployer | Deploy to production, in the `production` environment | Push release images, deploy the production service only |

A pull request's jobs can't sign in: their tokens name a pull request, which nothing trusts, and pull requests from
forks get no token.

## Images

Images are kept in Google Artifact Registry. Its cleanup policy
([`deploy/artifact-registry-cleanup.json`](../deploy/artifact-registry-cleanup.json)) keeps every release image
(`v*`) and the five newest images, and deletes the other ones after a week.

The weekly security scan ([Testing and quality](testing-and-quality.md#continuous-integration)) scans the image
production runs, pulled from the registry.
