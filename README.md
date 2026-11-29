# Apigee X CI/CD with Cloud Build and GitHub

Deploys Apigee X API proxies, plus their environment config (Target Servers and KVMs), to **dev → test → prod** with Google Cloud Build and GitHub triggers.

| Event in GitHub | Environment | Approval |
|---|---|---|
| Push or merge to `main` that touches `proxies/<proxy>/**` | `dev` | Automatic |
| Tag `<proxy>-vX.Y.Z-rc` | `test` | Automatic |
| Tag `<proxy>-vX.Y.Z` | `prod` | **Manual approval in Cloud Build** |

Every build runs this pipeline (`cloudbuild.yaml`):

```
lint (apigeelint) ──► token (gcloud) ──► deploy (Maven: Target Servers + KVMs, then proxy) ──► smoke test (curl /hello == 200)
```

---

## Table of contents

1. [Repository structure](#1-repository-structure)
2. [Prerequisites](#2-prerequisites)
3. [Create the GitHub repository](#3-create-the-github-repository)
4. [Replace the placeholder values](#4-replace-the-placeholder-values)
5. [Set up Google Cloud](#5-set-up-google-cloud)
6. [Connect GitHub to Cloud Build](#6-connect-github-to-cloud-build)
7. [Create the Cloud Build triggers](#7-create-the-cloud-build-triggers)
8. [Protect the main branch (recommended)](#8-protect-the-main-branch-recommended)
9. [Release flow: dev → test → prod](#9-release-flow-dev--test--prod)
10. [Verify the deployment](#10-verify-the-deployment)
11. [Run a deployment locally (optional)](#11-run-a-deployment-locally-optional)
12. [Add a new proxy](#12-add-a-new-proxy)
13. [Troubleshooting](#13-troubleshooting)
14. [Rollback](#14-rollback)
15. [Cleanup](#15-cleanup)

---

## 1. Repository structure

```
.
├── cloudbuild.yaml                  # Shared pipeline; each trigger passes different substitutions
├── setup-triggers.sh                # Creates the dev/test/prod triggers for one proxy
├── .gitignore
└── proxies/
    └── hello-proxy/
        ├── pom.xml                  # Maven: apigee-config-maven-plugin + apigee-edge-maven-plugin
        ├── apiproxy/                # The proxy bundle
        │   ├── hello-proxy.xml
        │   ├── proxies/default.xml  # BasePath /hello
        │   └── targets/default.xml  # Uses Target Server "backend", path /get
        ├── resources/edge/env/      # Per-environment config
        │   ├── dev/  {targetServers.json, kvms.json}
        │   ├── test/ {targetServers.json, kvms.json}
        │   └── prod/ {targetServers.json, kvms.json}
        └── tests/
            └── smoke.sh             # Expects HTTP 200 from https://<host>/hello
```

The proxy code is the same in every environment. Only `resources/edge/env/<env>/` changes, so each environment can point at its own backend.

---

## 2. Prerequisites

| Item | Notes |
|---|---|
| GCP project with **Apigee X** provisioned | The Apigee org name is the same as the GCP project ID |
| Apigee environments `dev`, `test` and `prod` | Create them in **Apigee → Management → Environments** |
| An environment group for each environment, with a hostname that resolves | For example `api-dev.example.com`, `api-test.example.com` and `api.example.com`, routed through your load balancer |
| GitHub account or organization | You need admin rights on the repo to install the Cloud Build app |
| Tools | `git`, `gcloud` CLI (or Cloud Shell). Java 17 and Maven 3.9 are only needed to deploy from your own machine |
| Your GCP role | Project Owner, or enough rights to manage IAM, Cloud Build and Apigee |

---

## 3. Create the GitHub repository

### Option A: GitHub website
1. Go to **https://github.com/new**.
2. Name it, for example `apigee-proxies`. Choose **Private**. Do **not** add a README, `.gitignore` or license (this repo already has them).
3. Click **Create repository**.

### Option B: GitHub CLI
```bash
gh repo create my-github-org/apigee-proxies --private
```

### Push this folder
From inside this folder (`apigee-cicd/`):

```bash
git init -b main
git add .
git commit -m "Initial Apigee CI/CD template"
git remote add origin https://github.com/my-github-org/apigee-proxies.git
git push -u origin main
```

> Do the first push **before** you create the triggers. Otherwise this first push starts a dev build while the values are still placeholders. If that happens, it simply fails and nothing is deployed.

---

## 4. Replace the placeholder values

| File | Field | Replace with |
|---|---|---|
| `cloudbuild.yaml` | `_ORG` | Your GCP project ID (this is only the default; the triggers override it) |
| `cloudbuild.yaml` | `_APIGEE_HOST` | Your dev hostname (this is only the default) |
| `setup-triggers.sh` | `PROJECT` | Your GCP project ID |
| `setup-triggers.sh` | `REPO_OWNER` / `REPO_NAME` | Your GitHub org or user and the repo name |
| `setup-triggers.sh` | `_APIGEE_HOST=` in each trigger | The hostnames of your dev, test and prod environment groups |
| `proxies/hello-proxy/resources/edge/env/<env>/targetServers.json` | `host` | The real backend for each environment. **For a demo, use `httpbin.org`** (the target path is `/get`) |
| `proxies/hello-proxy/resources/edge/env/<env>/kvms.json` | `entry` | Any config values your proxy needs |

Then commit and push:

```bash
git add .
git commit -m "Configure project values"
git push
```

---

## 5. Set up Google Cloud

Run this in **Cloud Shell**, or in a terminal where `gcloud` is logged in.

```bash
PROJECT=my-gcp-project
gcloud config set project $PROJECT
```

### 5.1 Enable the APIs
```bash
gcloud services enable \
  cloudbuild.googleapis.com \
  apigee.googleapis.com \
  iam.googleapis.com
```

### 5.2 Create the build service account
```bash
gcloud iam service-accounts create apigee-cicd \
  --display-name="Apigee CI/CD (Cloud Build)"

SA=apigee-cicd@$PROJECT.iam.gserviceaccount.com
```

### 5.3 Grant it the roles it needs
```bash
for ROLE in \
  roles/apigee.apiAdminV2 \
  roles/apigee.environmentAdmin \
  roles/logging.logWriter
do
  gcloud projects add-iam-policy-binding $PROJECT \
    --member="serviceAccount:$SA" --role="$ROLE" --condition=None
done
```

| Role | Why |
|---|---|
| `roles/apigee.apiAdminV2` | Import and deploy proxy revisions |
| `roles/apigee.environmentAdmin` | Create and update Target Servers and KVMs |
| `roles/logging.logWriter` | Write build logs (`CLOUD_LOGGING_ONLY` is set in `cloudbuild.yaml`) |

### 5.4 Let the people who create triggers use the service account
```bash
gcloud iam service-accounts add-iam-policy-binding $SA \
  --member="user:YOUR_EMAIL" --role="roles/iam.serviceAccountUser"
```

### 5.5 Name the prod approvers
Anyone who should approve prod builds needs this role:
```bash
gcloud projects add-iam-policy-binding $PROJECT \
  --member="user:APPROVER_EMAIL" --role="roles/cloudbuild.builds.approver"
```

---

## 6. Connect GitHub to Cloud Build

`gcloud builds triggers create github` only works after the repo is connected.

1. In the Google Cloud Console, open **Cloud Build → Triggers**. Use the region **global**.
2. Click **Connect repository**.
3. Select **GitHub (Cloud Build GitHub App)** and click **Continue**.
4. Sign in to GitHub and click **Install Google Cloud Build**. Choose your org or user, then select **Only select repositories → apigee-proxies**.
5. Back in the Console, tick the repo, accept the terms and click **Connect**.
6. When it offers to **Create a trigger**, skip it. The script in the next step creates the triggers.

---

## 7. Create the Cloud Build triggers

```bash
bash setup-triggers.sh
```

This creates three triggers for `hello-proxy`:

| Trigger | Fires on | Environment |
|---|---|---|
| `hello-proxy-dev` | branch `^main$`, files `proxies/hello-proxy/**` | dev |
| `hello-proxy-test` | tag `^hello-proxy-v.*-rc$` | test |
| `hello-proxy-prod` | tag `^hello-proxy-v[0-9.]+$` + `--require-approval` | prod |

Check them:
```bash
gcloud builds triggers list --format="table(name, github.push.branch, github.push.tag)"
```

---

## 8. Protect the main branch (recommended)

Every merge to `main` deploys to dev, so changes should go through pull requests.

In GitHub, open **Settings → Branches → Add branch ruleset** (or *Add rule*) for `main`:
- ✅ Require a pull request before merging (at least 1 approval)
- ✅ Block force pushes
- ✅ Restrict deletions

To limit who can push prod tags, go to **Settings → Rules → Rulesets → New tag ruleset**, set the target to `*-v*`, and allow only release managers to create tags.

---

## 9. Release flow: dev → test → prod

### Deploy to dev
```bash
git checkout -b feature/change-hello
# edit files under proxies/hello-proxy/
git commit -am "Change hello proxy"
git push -u origin feature/change-hello
```
Open a pull request on GitHub and merge it into `main`. The **`hello-proxy-dev`** build starts automatically.

### Promote to test
```bash
git checkout main && git pull
git tag hello-proxy-v1.0.0-rc
git push origin hello-proxy-v1.0.0-rc
```
The **`hello-proxy-test`** build starts.

### Promote to prod
```bash
git tag hello-proxy-v1.0.0
git push origin hello-proxy-v1.0.0
```
The **`hello-proxy-prod`** build waits as *Awaiting approval*. To approve it:
- **Console:** open **Cloud Build → History**, click the build, then click **Approve**.
- **CLI:** `gcloud builds approve BUILD_ID --project=$PROJECT`

Optionally, create a GitHub Release from the tag: **Releases → Draft a new release → choose `hello-proxy-v1.0.0`**.

---

## 10. Verify the deployment

1. **Cloud Build → History:** all 4 steps are green (`lint`, `token`, `deploy`, `smoke-test`).
2. **Call the proxy:**
   ```bash
   curl -i https://api-dev.example.com/hello
   ```
   It should return `HTTP/2 200` with the backend's response.
3. **In the Apigee console:**
   - **Proxy development → API proxies → hello-proxy:** a new revision is deployed to the environment.
   - **Management → Environments → dev → Target servers:** `backend` points to your dev host.
   - **Management → Environments → dev → Key value maps:** `hello-proxy-config` exists.
4. **Debug:** open the proxy and use the **Debug** tab to start a session and watch live traffic.

---

## 11. Run a deployment locally (optional)

You need Java 17, Maven 3.9 and `gcloud` logged in as a user with the Apigee roles.

**Bash:**
```bash
cd proxies/hello-proxy
npx --yes apigeelint -s apiproxy -f table.js
mvn -B clean install -Pgoogleapi -Dorg=my-gcp-project -Denv=dev -Dbearer=$(gcloud auth print-access-token)
bash tests/smoke.sh api-dev.example.com
```

**PowerShell:**
```powershell
cd proxies\hello-proxy
mvn -B clean install -Pgoogleapi "-Dorg=my-gcp-project" "-Denv=dev" "-Dbearer=$(gcloud auth print-access-token)"
```

---

## 12. Add a new proxy

1. Copy the template:
   ```bash
   cp -r proxies/hello-proxy proxies/orders-proxy
   ```
2. In the new folder, update:
   - `apiproxy/hello-proxy.xml`: rename the file to `orders-proxy.xml` and set `name="orders-proxy"`
   - `apiproxy/proxies/default.xml`: set `<BasePath>`, for example `/orders`
   - `pom.xml`: set `<artifactId>orders-proxy</artifactId>`
   - `resources/edge/env/*/`: set the backend hosts and the KVM name
   - `tests/smoke.sh`: change the path from `/hello` to the new base path
3. In `setup-triggers.sh`, set `PROXY=orders-proxy` and run it again.
4. Commit, open a PR and merge. Only `orders-proxy-dev` fires, because of `--included-files`.

Tags are per proxy (`orders-proxy-v1.0.0`), so each proxy is released on its own schedule.

---

## 13. Troubleshooting

| Symptom | Likely cause and fix |
|---|---|
| `setup-triggers.sh` fails with *repository not found / not connected* | Step 6 isn't done, or the GitHub app doesn't have access to this repo |
| Trigger creation fails with a service account permission error | You're missing `roles/iam.serviceAccountUser` on the service account (step 5.4) |
| Build doesn't start on push | The changed files aren't under `proxies/<proxy>/**`, or the branch isn't `main` |
| `lint` step fails | apigeelint found errors in the bundle. Read the table in the log and fix the XML |
| `deploy` step returns **403** | The service account is missing `apigee.apiAdminV2` or `apigee.environmentAdmin` |
| `deploy` step returns **404** for the org or environment | `_ORG` or `_ENV` is wrong, or that environment doesn't exist in Apigee |
| `deploy` reports a Maven plugin that can't be resolved | Check the latest versions of `apigee-config-maven-plugin` and `apigee-edge-maven-plugin` on Maven Central and update `pom.xml` |
| `smoke-test` returns **000** | The hostname doesn't resolve, or there's no environment group or load balancer for it |
| `smoke-test` returns **404** | The environment isn't attached to that environment group, or the base path doesn't match |
| `smoke-test` returns **503 / 502** | The target server host can't be reached. Check `targetServers.json` |
| Smoke test fails sometimes and passes on retry | The deployment needs more time to propagate. Increase `sleep` in `tests/smoke.sh` |
| Prod build is stuck | It's waiting for approval (step 9) |

---

## 14. Rollback

**Quickest:** in the Apigee console, open **API proxies → hello-proxy → Deployments**, pick the previous revision and click **Deploy**.

**Through the pipeline:** tag the last good commit with a new version and promote it again:
```bash
git tag hello-proxy-v1.0.1 <good-commit-sha>
git push origin hello-proxy-v1.0.1
```

---

## 15. Cleanup

```bash
for T in hello-proxy-dev hello-proxy-test hello-proxy-prod; do
  gcloud builds triggers delete $T --quiet
done
gcloud iam service-accounts delete apigee-cicd@$PROJECT.iam.gserviceaccount.com --quiet
```
Then undeploy or delete the proxy in the Apigee console, and delete the GitHub repo if you no longer need it (**Settings → Danger Zone**).
