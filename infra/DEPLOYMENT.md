# SunSip Cloud — deployment guide

This is the infrastructure half of the SunSip repository: one Terraform codebase that builds the
AWS platform, federates identity from Microsoft Entra ID, and copies backup data to Google Cloud.
`README.md` at the repository root documents the **application**; this file documents the platform.

Everything below is ordered. Deviating from the order is the usual cause of a failed build.

## 0. Prerequisites

| Tool | Version used |
|---|---|
| Terraform | 1.15.x |
| AWS CLI | 2.28.x (profile `terraform-sunsip`) |
| Docker Desktop | current |
| Node.js | 20+ |
| Google Cloud SDK | current (`gcloud`) |

- AWS account **311141538922**, region **ap-southeast-2**.
- `infra/main/terraform.tfvars` (gitignored) holds `alert_email`, the API keys, and optionally
  `jwt_secret` (see *Optional hardening* below).
- An MFA-armed session when anything touches the Terraform state bucket:
  ```powershell
  aws sts get-session-token --profile terraform-sunsip `
    --serial-number arn:aws:iam::311141538922:mfa/sunsip-cloud-mfa `
    --token-code <6 digits> > mfa-session.txt
  . .\arm-mfa.ps1     # arms this shell with AWS_ACCESS_KEY_ID / SECRET / SESSION_TOKEN
  ```

## 1. Bootstrap the state store (6 resources)

```powershell
cd infra\bootstrap
terraform init
terraform plan        # expect: Plan: 6 to add
terraform apply       # expect: Apply complete! Resources: 6 added
terraform output      # state_bucket + lock_table
```

Creates the S3 state bucket (versioning, AES256, public-access block, MFA-guarded deny policy)
and the DynamoDB lock table `sunsip-cloud-tf-locks`.

## 2. Initialise the platform module

```powershell
cd ..\main
terraform init        # backend "s3" → the bucket and lock table from step 1
. .\apply-targeted.ps1   # 2 ECR repositories + the ECS cluster only (3 to add)
terraform output ecr_repo_urls
```

The targeted apply exists because images need a registry before the services can pull them.

## 3. Build and push both images

```powershell
aws ecr get-login-password --region ap-southeast-2 |
  docker login --username AWS --password-stdin 311141538922.dkr.ecr.ap-southeast-2.amazonaws.com

$CITY = "<city repository URL from step 2>"
docker build -t $CITY:latest -t $CITY:<commit-sha> services/city-experience
docker push $CITY:latest
docker push $CITY:<commit-sha>

$USER = "<user repository URL from step 2>"
docker build -t $USER:latest -t $USER:<commit-sha> services/user-collection
docker push $USER:latest
docker push $USER:<commit-sha>
```

## 4. Build the platform

```powershell
terraform plan -out=tfplan      # ≈86 instances (depends on VPN + Google blocks)
terraform apply tfplan
terraform output                # alb_city_dns, alb_user_dns, app_url, …
```

### Optional hardening — application JWT secret

`services/user-collection` signs session cookies with `JWT_SECRET` and falls back to a development
string if the variable is absent. To inject a real value:

```hcl
# infra/main/terraform.tfvars
jwt_secret = "<48-character random value, e.g. openssl rand -base64 48>"
```

`terraform apply` then creates `aws_ssm_parameter.jwt_secret` (SecureString), wires it into the
container definition's `secrets` block, and adds the execution-role policy for
`ssm:GetParameters` + `kms:Decrypt`. Leaving the variable empty keeps the pre-hardening behaviour.

## 5. Verify

```powershell
aws ecs describe-services --cluster sunsip-cloud-cluster `
  --services sunsip-cloud-city-experience sunsip-cloud-user-collection `
  --query "services[].[serviceName,desiredCount,runningCount]" --output table

curl.exe -s http://<alb_city_dns>/healthz      # {"ok":true,"service":"city-experience"}
curl.exe -s http://<alb_user_dns>/healthz      # {"ok":true,"service":"user-collection"}
```

## 6. Publish the front end

```powershell
npm run build
aws s3 sync dist/ s3://sunsip-cloud-site-311141538922 --delete --profile terraform-sunsip
aws cloudfront create-invalidation --distribution-id <id> --paths "/*" --profile terraform-sunsip
```

Until this runs, `https://<app_url>` answers **403** — an empty bucket, not a fault.

## 7. Data and cross-cloud backup

```powershell
aws dynamodb export-table-to-point-in-time `
  --table-arn arn:aws:dynamodb:ap-southeast-2:311141538922:table/sunsip-data `
  --s3-bucket sunsip-cloud-artifacts-311141538922 --s3-prefix AWSDynamoDB/exports `
  --export-format DYNAMODB_JSON --profile terraform-sunsip

aws dynamodb list-exports --profile terraform-sunsip     # ExportStatus: COMPLETED
```

Then, in the Google Cloud console (project `sunsip-cloud-backup-71858`), create a Storage Transfer
job: **Amazon S3** source (artifacts bucket, prefix `AWSDynamoDB/`) → **GCS** destination
(`google_storage_bucket.ddb_backup`), running once immediately and every two days afterwards.

## 8. CI/CD

`git push` on the service branch triggers `sunsip-cloud-pipeline`:
Source (GitHub via CodeStar connection) → two parallel CodeBuild projects → two parallel
CodeDeploy blue/green deployments (`ECSAllAtOnce`, 10-minute termination wait, auto-rollback).

```powershell
aws codepipeline get-pipeline-state --name sunsip-cloud-pipeline `
  --query "stageStates[].[stageName,latestExecution.status]" --output table
aws deploy list-deployments --application-name sunsip-cloud-cd-city
```

## 9. Teardown (reverse order)

1. Delete the Google transfer job, empty and delete the GCS bucket.
2. Empty both S3 buckets **including versions**:
   `node delete-versions.js` (with MFA armed) handles the state bucket.
3. `cd infra\main; terraform destroy`
4. `cd ..\bootstrap; terraform destroy` — state store goes last.
5. Verify: `aws ec2 describe-vpcs --query "length(Vpcs)"` → 1 (the account default),
   `aws dynamodb list-tables` → empty, billing → $0.00.
6. `Remove-Item mfa-session.txt`; clear `AWS_*` environment variables.

## Terraform layout

| File | Contains |
|---|---|
| `providers.tf` | AWS + Google providers, S3 backend with DynamoDB locking |
| `variables.tf` | 14 inputs (including `jwt_secret`) |
| `networking.tf` | VPC, 4 subnets across 2 AZs, route table, IGW, S3 gateway endpoint, security groups |
| `ecr.tf` | two repositories, scan-on-push |
| `ecs.tf`, `tasks.tf`, `services.tf` | cluster, task definitions, ECS services on the CodeDeploy controller |
| `albs.tf` | two ALBs, blue/green target groups, listeners, health checks |
| `autoscaling.tf` | step-scaling policies and the four CPU alarms |
| `cicd.tf` | CodeStar connection, CodeBuild, CodeDeploy, pipeline, least-privilege roles |
| `iam.tf` | execution, task, pipeline, CodeBuild and CodeDeploy roles; SSM read policy |
| `s3.tf`, `cdn.tf` | site + artifacts buckets, CloudFront distribution and OAC |
| `federation.tf` | SAML provider and the two federated roles |
| `google_backup.tf` | GCS bucket, service account, IAM binding |
| `openvpn.tf` | optional private-bridge appliance |
