# SunSip Cloud ☁️🌤️🍹

The **SunSip** web application, rebuilt as a production-shaped **multi-cloud platform**: the front end,
two containerised microservices, and all of the infrastructure that runs them — described in
Terraform, built by a pipeline, and destroyed from the same code.

It suggests cocktails based on your city's weather and local drinking culture.
**AWS runs the application, Microsoft Entra ID authenticates the operators, and Google Cloud keeps
the backup copy.**

> **[🎥 Product demo — the original SunSip application](https://www.youtube.com/watch?v=1sULUH36Eow)**

---

## What is in this repository

| Path | What it is |
|---|---|
| `src/`, `index.html`, `vite.config.ts` | The React + TypeScript front end (Vite build, Tailwind) |
| `services/city-experience/` | Microservice 1 — weather, landmark and cocktail suggestion (Node, port 4001) |
| `services/user-collection/` | Microservice 2 — accounts, saved combinations, preferences (Node, port 4002) |
| `infra/bootstrap/` | Terraform root module: the state bucket, its protections and the DynamoDB lock table |
| `infra/main/` | Terraform root module: the AWS platform, the Entra federation and the Google backup |
| `infra/DEPLOYMENT.md` | **The ordered deployment guide** — build, verify and tear down |
| `deploy/<service>/appspec.yaml` | CodeDeploy definitions used by the pipeline's blue/green deployments |
| `api/`, `supabase/` | The earlier single-cloud implementation, kept for reference |

A printable rebuild runbook (74 steps, each with its code, expected outcome and the reason it exists)
ships with the assessment; `infra/DEPLOYMENT.md` is the same sequence inside the repository.

---

## Stack

### Infrastructure as code

| Piece | Used here |
|---|---|
| Terraform | 1.15.x — two root modules, 14 input variables, 33 outputs |
| Remote state | S3 bucket `sunsip-cloud-tfstate-311141538922` (versioned, AES256, public access blocked, MFA-guarded deny policy) + DynamoDB lock table `sunsip-cloud-tf-locks` |

### Amazon Web Services — region `ap-southeast-2`

| Service | Role |
|---|---|
| VPC | 10.0.0.0/16, four public subnets across two AZs, internet gateway, S3 gateway endpoint |
| ECS on Fargate | One cluster, two task definitions (0.25 vCPU / 512 MB), two services on the CodeDeploy controller |
| ECR | Two private repositories, scan-on-push, images tagged `latest` and commit SHA |
| Application Load Balancer | Two public ALBs, blue + green target groups per service, `/healthz` health checks |
| Application Auto Scaling | Four step-scaling policies; CloudWatch alarms at 70 % (scale out) and 30 % (scale in) |
| CloudWatch / SNS | Container logs (7-day retention), four alarms, one alerts topic, EventBridge rule for failed pipelines |
| DynamoDB | `sunsip-data` (PK/SK plus two GSIs, on-demand capacity) |
| S3 + CloudFront | Private site bucket served only through CloudFront with origin access control |
| CodePipeline → CodeBuild → CodeDeploy | Source → two parallel builds → two parallel blue/green deployments |
| IAM | Seven roles with inline least-privilege policies, plus the SAML-federated pair (`DevOpsEngineer`, `ReadOnlyAuditor`) |

### Microsoft Azure — Entra ID

Tenant `elenacloudengoutlook.onmicrosoft.com`, enterprise application `AWS-SunSip`, SAML 2.0 single
sign-on into AWS, MFA enforced by security defaults, role claim mapping the two IAM roles above.

### Google Cloud — region `europe-north1`

A GCS bucket, a service account limited to that bucket, and a Storage Transfer job that copies the
DynamoDB export from S3 once now and every two days afterwards.

### Application

| Layer | Used here |
|---|---|
| Front end | React 18, TypeScript, Vite 5, Tailwind, Zustand, Framer Motion |
| Services | Node 20, Express, `bcryptjs` password hashing, JWT session cookie (HttpOnly, 7-day) |
| Containers | Docker — `services/city-experience/Dockerfile`, `services/user-collection/Dockerfile` |

---

## What you need before starting

| Requirement | Notes |
|---|---|
| Terraform 1.15.x | `terraform version` |
| AWS CLI v2 | profile `terraform-sunsip`, account **311141538922**, region `ap-southeast-2` |
| Docker Desktop | to build the two service images |
| Node.js 20+ | front-end build and the services |
| Google Cloud SDK | `gcloud`, project `sunsip-cloud-backup-71858` |
| An AWS user with MFA | the state bucket **denies deletes without an MFA claim** — arm a session first |
| `infra/main/terraform.tfvars` | holds `alert_email`, the API keys and optionally `jwt_secret`; **gitignored** |

Windows PowerShell is assumed in `infra/DEPLOYMENT.md`; the commands translate directly to bash.

---

## How to run it

The full ordered guide is **[`infra/DEPLOYMENT.md`](infra/DEPLOYMENT.md)**. In short:

```powershell
# 0 — arm an MFA session (the state bucket refuses deletes without one)
aws sts get-session-token --profile terraform-sunsip `
  --serial-number arn:aws:iam::311141538922:mfa/sunsip-cloud-mfa `
  --token-code <6 digits> > mfa-session.txt
. .\arm-mfa.ps1

# 1 — the state store first: bucket, protections, lock table
cd infra\bootstrap ; terraform init ; terraform apply

# 2 — connect the platform module, then create only what the images need
cd ..\main ; terraform init ; . .\apply-targeted.ps1

# 3 — build and push both service images to ECR (latest + commit SHA)

# 4 — the platform
terraform plan -out=tfplan ; terraform apply tfplan

# 5 — verify
curl.exe -s http://<alb_city_dns>/healthz      # {"ok":true,"service":"city-experience"}

# 6 — publish the front end
npm run build ; aws s3 sync dist/ s3://sunsip-cloud-site-311141538922 --delete

# 7 — tear it all down, in reverse (see DEPLOYMENT.md §9)
terraform destroy     # infra\main first, infra\bootstrap last
```

**Order matters**: bootstrap → main → images → platform → pipeline → teardown. Each step in
`infra/DEPLOYMENT.md` states what should appear on screen and why the step exists, so a mistake is
visible immediately instead of three steps later.

### Optional hardening — application JWT secret

`services/user-collection` signs session cookies with `JWT_SECRET` and falls back to a development
string when the variable is absent. Set a 32+ character value in `terraform.tfvars`:

```hcl
jwt_secret = "<48-character random value>"
```

Terraform then creates an SSM SecureString parameter, injects it through the container definition's
`secrets` block, and grants the execution role `ssm:GetParameters` and `kms:Decrypt`. Leaving the
value empty reproduces the build exactly as demonstrated.

---

## Cost and teardown

Everything here is designed to be destroyed:

- the state store outlives the platform and is removed **last**
- the versioned state bucket must be emptied of versions first — `node delete-versions.js`, with MFA armed
- the Google transfer job is console-owned and is deleted before Terraform removes its bucket
- after teardown the account holds only the AWS default VPC, and both clouds bill **$0.00**

## License

MIT — see [LICENSE](LICENSE).

## Acknowledgements

Weather data by [WeatherAPI](https://weatherapi.com/) · geocoding by [Geoapify](https://geoapify.com/) ·
images from [Pexels](https://pexels.com/) · icons by [Lucide](https://lucide.dev/).

Made with ❤️ and ☕ by Elena.
