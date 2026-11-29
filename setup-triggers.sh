#!/usr/bin/env bash
# Create the Cloud Build trigger (2nd gen) for one proxy. Run again for each new proxy:
#   PROXY=orders-proxy bash setup-triggers.sh
set -euo pipefail

PROJECT=liverx-apigee
REGION=me-central1
ENV=eval
CONNECTION=apigee-github
REPO=apigee-test-11292026
PROXY="${PROXY:-hello-proxy}"
SA="projects/${PROJECT}/serviceAccounts/apigee-cicd@${PROJECT}.iam.gserviceaccount.com"

# Any push or merge to main that changes this proxy deploys it to eval
gcloud builds triggers create github \
  --project="$PROJECT" --region="$REGION" --name="${PROXY}-${ENV}" \
  --repository="projects/${PROJECT}/locations/${REGION}/connections/${CONNECTION}/repositories/${REPO}" \
  --branch-pattern='^main$' \
  --included-files="proxies/${PROXY}/**" \
  --build-config=cloudbuild.yaml \
  --service-account="$SA" \
  --substitutions="_ORG=${PROJECT},_ENV=${ENV},_PROXY=${PROXY}"
