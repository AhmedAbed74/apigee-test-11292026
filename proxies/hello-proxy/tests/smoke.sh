#!/usr/bin/env bash
# Smoke test: wait until the proxy's deployment in the environment is READY.
# (The eval org has no external load balancer, so we check deployment status
# through the Apigee API instead of calling the proxy over HTTP.)
set -euo pipefail
ORG="$1"
ENV="$2"
PROXY="$3"

for i in $(seq 1 24); do
  STATE=$(gcloud apigee deployments describe \
            --organization="$ORG" --environment="$ENV" --api="$PROXY" \
            --format='value(state)' 2>/dev/null || echo "UNKNOWN")
  REV=$(gcloud apigee deployments describe \
            --organization="$ORG" --environment="$ENV" --api="$PROXY" \
            --format='value(revision)' 2>/dev/null || echo "?")
  echo "Attempt ${i}: ${PROXY} revision ${REV} in ${ENV} is ${STATE}"
  case "$STATE" in
    READY) echo "Smoke test passed"; exit 0 ;;
    ERROR) echo "Smoke test failed: deployment is in ERROR"; exit 1 ;;
  esac
  sleep 5
done

echo "Smoke test failed: deployment did not become READY in 2 minutes"
exit 1
