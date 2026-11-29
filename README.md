# Apigee X CI/CD with Cloud Build and GitHub

Every push or merge to `main` that changes a proxy under `proxies/<proxy>/` automatically lints it, deploys its config and the proxy to the Apigee **`eval`** environment, and checks that the deployment is ready.

| Item | Value |
|---|---|
| GCP project / Apigee org | `liverx-apigee` |
| Apigee environment | `eval` |
| GitHub repo | `AhmedAbed74/apigee-test-11292026` |
| Cloud Build connection | `apigee-github` (2nd gen, region `me-central1`) |
| Trigger | `hello-proxy-eval` (region `me-central1`) |
| Build service account | `apigee-cicd@liverx-apigee.iam.gserviceaccount.com` |

```
push to main ──► lint (apigeelint) ──► token ──► deploy (Maven: Target Servers + KVMs, then proxy) ──► smoke test (deployment READY)
```

---

## 1. Repository structure

```
.
├── cloudbuild.yaml                  # The pipeline (the trigger passes _ORG, _ENV, _PROXY)
├── setup-triggers.sh                # Creates a trigger for one proxy (1st-gen version; see section 4)
└── proxies/
    └── hello-proxy/
        ├── pom.xml                  # Maven: apigee-config-maven-plugin + apigee-edge-maven-plugin
        ├── apiproxy/                # The proxy bundle (BasePath /hello → Target Server "backend" /get)
        ├── resources/edge/env/eval/ # targetServers.json (httpbin.org), kvms.json
        └── tests/smoke.sh           # Waits until the deployment state is READY
```

> The `eval` org has **no external load balancer**, so the proxy can't be called from the internet. That's why the smoke test checks deployment status through the Apigee API instead of sending an HTTP request.

---

## 2. Day-to-day: deploy a change

```bash
git checkout -b feature/my-change
# edit files under proxies/hello-proxy/
git commit -am "Describe the change"
git push -u origin feature/my-change
```

Open a pull request on GitHub and merge it into `main`. The `hello-proxy-eval` build starts automatically.

Run the build by hand (without pushing):
```bash
gcloud builds triggers run hello-proxy-eval --branch=main --region=me-central1 --project=liverx-apigee
```

Watch builds: **Cloud Build → History**, region **me-central1**:
https://console.cloud.google.com/cloud-build/builds;region=me-central1?project=liverx-apigee

---

## 3. Verify a deployment

- **Cloud Build:** all 4 steps (`lint`, `token`, `deploy`, `smoke-test`) are green.
- **CLI:**
  ```bash
  gcloud apigee deployments describe --organization=liverx-apigee --environment=eval --api=hello-proxy
  ```
  This should show `state: READY` and the new revision.
- **Apigee console:** under **Proxy development → API proxies → hello-proxy**, check the deployed revision. Under **Management → Environments → eval**, check that the `backend` target server and the `hello-proxy-config` KVM exist.
- **Debug:** on the proxy's **Debug** tab, start a session to see live traffic. Calling the proxy needs network access to the Apigee runtime, for example from a VM in the peered VPC.

---

## 4. How this was set up (to repeat it in another project)

```bash
PROJECT=liverx-apigee; REGION=me-central1; NUM=$(gcloud projects describe $PROJECT --format='value(projectNumber)')

# 4.1 Build service account and roles
gcloud iam service-accounts create apigee-cicd --project=$PROJECT
SA=apigee-cicd@$PROJECT.iam.gserviceaccount.com
for R in roles/apigee.apiAdminV2 roles/apigee.environmentAdmin roles/logging.logWriter; do
  gcloud projects add-iam-policy-binding $PROJECT --member="serviceAccount:$SA" --role=$R --condition=None
done

# 4.2 Secret Manager (stores the GitHub token for the connection)
gcloud services enable secretmanager.googleapis.com --project=$PROJECT
gcloud projects add-iam-policy-binding $PROJECT \
  --member="serviceAccount:service-$NUM@gcp-sa-cloudbuild.iam.gserviceaccount.com" \
  --role=roles/secretmanager.admin --condition=None

# 4.3 GitHub connection. The command prints a link: open it, choose the Google account that
#     has access to the project, then authorize and install the Cloud Build app on GitHub
gcloud builds connections create github apigee-github --region=$REGION --project=$PROJECT
gcloud builds connections describe apigee-github --region=$REGION --project=$PROJECT \
  --format='value(installationState.stage)'      # must say COMPLETE

# 4.4 Link the repo
gcloud builds repositories create apigee-test-11292026 \
  --remote-uri=https://github.com/AhmedAbed74/apigee-test-11292026.git \
  --connection=apigee-github --region=$REGION --project=$PROJECT

# 4.5 Trigger
gcloud builds triggers create github --project=$PROJECT --region=$REGION --name=hello-proxy-eval \
  --repository=projects/$PROJECT/locations/$REGION/connections/apigee-github/repositories/apigee-test-11292026 \
  --branch-pattern='^main$' --included-files='proxies/hello-proxy/**' --build-config=cloudbuild.yaml \
  --service-account=projects/$PROJECT/serviceAccounts/$SA \
  --substitutions=_ORG=$PROJECT,_ENV=eval,_PROXY=hello-proxy
```

> The Google account in the browser must be the one that has access to the GCP project. The GitHub account can be different, and that's fine.

---

## 5. Add a new proxy

1. `cp -r proxies/hello-proxy proxies/orders-proxy`
2. In the new folder:
   - Rename `apiproxy/hello-proxy.xml` to `orders-proxy.xml` and set `name="orders-proxy"`.
   - Set `<BasePath>` in `apiproxy/proxies/default.xml`, for example `/orders`.
   - Set `<artifactId>orders-proxy</artifactId>` in `pom.xml`.
   - Change the backend host and KVM name in `resources/edge/env/eval/`.
3. Create its trigger with the command in step 4.5, using `--name=orders-proxy-eval`, `--included-files='proxies/orders-proxy/**'` and `_PROXY=orders-proxy`.
4. Commit, open a PR and merge.

---

## 6. Troubleshooting

| Symptom | Fix |
|---|---|
| Build doesn't start on push | Only changes under `proxies/<proxy>/**` on `main` trigger a build |
| `lint` fails | Read the apigeelint table in the log and fix the XML |
| `deploy` returns 403 | The build service account is missing `apigee.apiAdminV2` or `apigee.environmentAdmin` |
| `deploy` returns 404 | `_ORG` / `_ENV` is wrong, or that environment doesn't exist |
| Maven plugin can't be resolved | Update the plugin versions in `pom.xml` to the latest on Maven Central |
| `smoke-test` ends in ERROR or times out | Open the proxy's deployment in the Apigee console to see the error (often an unknown Target Server or a bad bundle) |
| Connection stuck at `PENDING_USER_OAUTH` | Open the link again, choose the Google account that has access to the project, and finish both Authorize and Install on GitHub |
| Console says "You need additional access" | The browser is signed in to Google with the wrong account. Switch to the project account |

## 7. Rollback

In the Apigee console, open **API proxies → hello-proxy → Deployments**, choose the previous revision and click **Deploy**. Or revert the commit on `main`, which starts a new build.

## 8. Cleanup

```bash
gcloud builds triggers delete hello-proxy-eval --region=me-central1 --project=liverx-apigee
gcloud builds repositories delete apigee-test-11292026 --connection=apigee-github --region=me-central1 --project=liverx-apigee
gcloud builds connections delete apigee-github --region=me-central1 --project=liverx-apigee
gcloud iam service-accounts delete apigee-cicd@liverx-apigee.iam.gserviceaccount.com --project=liverx-apigee
```
