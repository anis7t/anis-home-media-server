# AWS Staging Pilot ($100 / 2–3 Month Credit Target)

This Terraform configuration provisions a single-replica AWS staging pilot designed to stay within **~$20–$24/month** on `$100` AWS credits over 2–3 months:

- **1× EC2 (`t3.small`, `linux/amd64`, 40 GB `gp3` EBS)** running Docker + PostgreSQL 18.4 + one-shot `migrate` (`media-server-api migrate`) + `media-server-api` (`MEDIA_SERVER_RUN_MIGRATIONS=false`, `/readyz` gated) + Caddy TLS (no EKS `$73/mo` control plane, no `$32/mo` NAT Gateway, no `$18/mo` ALB).
- **Private Amazon S3 bucket** for the ~180 GB media library (`~$4.14/mo`), fronted by **Amazon CloudFront (OAC)** (`1 TB/month` free internet egress tier).
- **Amazon ECR** (immutable tags, 5-image lifecycle retention) + **GitHub Actions OIDC** role.
- **AWS Budgets** alerts at `62.5%` (`$25`) and `100%` (`$40`).

> **Region Note:** Set `aws_region` to your AWS project's assigned Region (e.g. `ap-southeast-2` or `ap-south-1` in `~/.aws/config`), and set `AWS_PROFILE` if using a named CLI profile (`ahms-aws-project`).

## Usage

```powershell
# 1. Authenticate AWS CLI locally (short-term auto-rotating credentials; requires AWS CLI >= 2.32.0)
$env:AWS_PROFILE = "ahms-aws-project"
aws login --profile $env:AWS_PROFILE
$region = aws configure get region --profile $env:AWS_PROFILE

# 2. (Recommended) Generate a CloudFront RSA keypair in gitignored secrets/
openssl genrsa -out secrets/cf-private.pem 2048
openssl rsa -pubout -in secrets/cf-private.pem -out secrets/cf-public.pem

# 3. Initialize and inspect plan (never commit terraform.tfstate, *.pem, or *.tfvars with emails/keys)
cd infra/aws-pilot
terraform init
terraform plan `
  -var="aws_region=$region" `
  -var="public_domain=staging.example.com" `
  -var='budget_alert_emails=["you@example.com"]' `
  -var="cloudfront_public_key_pem=$(Get-Content -Raw ..\..\secrets\cf-public.pem)"

# 4. Provision when ready
terraform apply `
  -var="aws_region=$region" `
  -var="public_domain=staging.example.com" `
  -var='budget_alert_emails=["you@example.com"]' `
  -var="cloudfront_public_key_pem=$(Get-Content -Raw ..\..\secrets\cf-public.pem)"

# 5. Build/push the linux/amd64 container image to ECR by immutable digest (@sha256:...),
#    then update MEDIA_SERVER_IMAGE (and MEDIA_SERVER_CLOUDFRONT_PRIVATE_KEY_PEM / OAuth / TMDb)
#    in /opt/media-server/.env via SSM without recreating EC2 or wiping pgdata:
aws ssm start-session --profile $env:AWS_PROFILE --region $region --target <ec2_instance_id>
# On host:
#   sudo sed -i 's|^MEDIA_SERVER_IMAGE=.*|MEDIA_SERVER_IMAGE=<ecr_repository_url>@sha256:<digest>|' /opt/media-server/.env
#   aws ecr get-login-password --region <aws_region> | sudo docker login --username AWS --password-stdin <ecr_registry>
#   sudo docker compose -f /opt/media-server/compose.yaml up -d

# 6. Upload 1–2 small test clips first before syncing 180 GB
aws s3 cp sample.mp4 s3://<s3_media_bucket>/sample.mp4 --profile $env:AWS_PROFILE

# 7. Stop compute overnight or tear down cleanly when finished
aws ec2 stop-instances --profile $env:AWS_PROFILE --region $region --instance-ids <ec2_instance_id>
terraform destroy -var="aws_region=$region"
```
