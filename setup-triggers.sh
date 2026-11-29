#!/usr/bin/env bash
# Create the Cloud Build trigger for one proxy. Run again for each new proxy.
set -euo pipefail

PROJECT=liverx-apigee
ENV=eval
REPO_OWNER="${REPO_OWNER:?set REPO_OWNER to the GitHub owner}"
REPO_NAME="${REPO_NAME:?set REPO_NAME to the GitHub repo name}"
PROXY="${PROXY:-hello-proxy}"
SA="projects/${PROJECT}/serviceAccounts/apigee-cicd@${PROJECT}.iam.gserviceaccount.com"

# Any push or merge to main that changes this proxy deploys it to eval
gcloud builds triggers create github \
  --project="$PROJECT" --name="${PROXY}-${ENV}" \
  --repo-owner="$REPO_OWNER" --repo-name="$REPO_NAME" \
  --branch-pattern='^main$' \
  --included-files="proxies/${PROXY}/**" \
  --build-config=cloudbuild.yaml \
  --service-account="$SA" \
  --substitutions="_ORG=${PROJECT},_ENV=${ENV},_PROXY=${PROXY}"
