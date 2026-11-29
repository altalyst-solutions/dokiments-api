#!/usr/bin/env bash
# Deploys an image to a Cloud Run service: a new revision without traffic first, checked on its own address, and only
# then given all the traffic. An image that doesn't start, or can't reach Redis or Firestore, never serves a request,
# and the previous revision keeps serving. Every setting is passed on every deployment, so the service always matches
# its GitHub environment; a change made in the Cloud Run console is undone by the next deployment.
#
# Used by the deployment jobs in ci.yml (staging) and release.yml (production). Needs gcloud, signed in with the
# environment's deployer, plus jq and curl.
#
# Usage: IMAGE=<registry>/dokiments-api@sha256:... VARS_JSON='<the variables as JSON>' scripts/deploy-cloud-run.sh
#
# VARS_JSON holds the repository's and the environment's GitHub variables (toJSON(vars) in a workflow):
#   GCP_PROJECT, GCP_REGION, CLOUD_RUN_SERVICE, RUNTIME_SERVICE_ACCOUNT, CONFIG_SECRET, MAX_INSTANCES: required.
#   FIREBASE_PROJECT_ID, SITE_URL: required, passed to the API.
#   GOOGLE_CLIENT_ID, EMAIL_ALLOW_LIST, EMAIL_FROM, EMAIL_REPLY_TO, DOCUMENT_SHARING_ENABLED, TIER_LOCKS_ENABLED:
#   passed to the API when set, so its defaults apply otherwise.
# GitHub prints this step's environment, VARS_JSON included, in the public log. So a variable must never hold a
# secret or anything personal, such as the addresses of EMAIL_ALLOW_LIST: those go in the secret file instead.
set -euo pipefail

: "${IMAGE:?IMAGE must be the image to deploy, by digest}"
: "${VARS_JSON:?VARS_JSON must hold the GitHub variables as JSON}"

var() { jq -r --arg name "$1" '.[$name] // empty' <<<"$VARS_JSON"; }
required() {
  local value
  value="$(var "$1")"
  if [[ -z "$value" ]]; then
    echo "::error::The GitHub variable $1 isn't set for this environment." >&2
    exit 1
  fi
  printf '%s' "$value"
}

project="$(required GCP_PROJECT)"
region="$(required GCP_REGION)"
service="$(required CLOUD_RUN_SERVICE)"
runtime_account="$(required RUNTIME_SERVICE_ACCOUNT)"
config_secret="$(required CONFIG_SECRET)"
max_instances="$(required MAX_INSTANCES)"
required FIREBASE_PROJECT_ID >/dev/null
required SITE_URL >/dev/null

# The API's environment variables, as a file: a value such as EMAIL_ALLOW_LIST contains commas, which --set-env-vars
# would split on. JSON is valid YAML. Unset and empty values are left out, so the API's defaults apply.
#  - SPRING_CONFIG_IMPORT reads the secrets from the mounted file (docs/configuration.md, "Secrets in a file").
#  - ASYNC_INLINE: Cloud Run gives an instance CPU only while it answers, so emails are sent before answering.
env_file="$(mktemp)"
trap 'rm -f "$env_file"' EXIT
jq '{
    SPRING_CONFIG_IMPORT: "file:/secrets/dokiments-api.properties",
    ASYNC_INLINE: "true",
    FIREBASE_PROJECT_ID: .FIREBASE_PROJECT_ID,
    SITE_URL: .SITE_URL,
    GOOGLE_CLIENT_ID: .GOOGLE_CLIENT_ID,
    EMAIL_ALLOW_LIST: .EMAIL_ALLOW_LIST,
    EMAIL_FROM: .EMAIL_FROM,
    EMAIL_REPLY_TO: .EMAIL_REPLY_TO,
    DOCUMENT_SHARING_ENABLED: .DOCUMENT_SHARING_ENABLED,
    TIER_LOCKS_ENABLED: .TIER_LOCKS_ENABLED
  } | with_entries(select(.value != null and .value != ""))' <<<"$VARS_JSON" >"$env_file"

# Request-based billing (--cpu-throttling) is what the free allowance covers. Startup CPU boost shortens cold starts.
# The JVM sizes its heap from the memory limit (MaxRAMPercentage in the Dockerfile).
gcloud run deploy "$service" \
  --project="$project" \
  --region="$region" \
  --image="$IMAGE" \
  --service-account="$runtime_account" \
  --cpu=1 \
  --memory=1Gi \
  --cpu-throttling \
  --cpu-boost \
  --concurrency=80 \
  --timeout=60 \
  --min-instances=0 \
  --max-instances="$max_instances" \
  --env-vars-file="$env_file" \
  --set-secrets="/secrets/dokiments-api.properties=${config_secret}:latest" \
  --no-traffic \
  --tag=candidate \
  --quiet

candidate_url="$(gcloud run services describe "$service" --project="$project" --region="$region" --format=json |
  jq -r '.status.traffic[] | select(.tag == "candidate") | .url')"

# /actuator/health answers {"status":"UP"} only when Redis and Firestore answer too. The first call also starts the
# revision's first instance, so each attempt allows for a cold start.
for attempt in $(seq 1 12); do
  if curl --silent --fail --max-time 60 "$candidate_url/actuator/health" | grep -q '"status":"UP"'; then
    gcloud run services update-traffic "$service" --project="$project" --region="$region" --to-latest --quiet
    service_url="$(gcloud run services describe "$service" --project="$project" --region="$region" \
      --format='value(status.url)')"
    echo "Deployed $IMAGE to $service_url"
    if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
      echo "url=$service_url" >>"$GITHUB_OUTPUT"
    fi
    exit 0
  fi
  echo "Attempt $attempt: the new revision isn't healthy yet."
  sleep 10
done

echo "::error::The new revision never became healthy, so traffic stays on the previous one. Its logs are in Cloud Logging."
exit 1
