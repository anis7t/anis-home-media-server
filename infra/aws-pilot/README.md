# AWS Staging Pilot ($100 / 2–3 Month Credit Target)

This Terraform configuration provisions the AWS staging pilot designed to stay within **~$20–$28/month** on `$100` AWS credits (with persistent stoppable Spot `c7i.8xlarge` transcode bursts costing `~$0.84/hr` only while jobs run):

- **1× API EC2 (`t3.small`, `linux/amd64`, `40 GB` root + optional `150 GB` `cache_ebs_size_gb` `gp3` EBS):** Runs Docker + PostgreSQL `18.4` (`:5432` exposed strictly to `worker-sg`) + one-shot `migrate` (`media-server-api migrate`) + `media-server-api` (`MEDIA_SERVER_RUN_MIGRATIONS=false`, `MEDIA_SERVER_RUN_TRANSCODE_WORKER=false`, `/readyz` gated) + Caddy TLS (`public_domain` HTTPS + optional edge `basic_auth`).
- **1× Dedicated Burst Transcode Worker EC2 (`c7i.8xlarge` persistent stoppable Spot, 32 vCPU / 64 GiB RAM, `20 GB` `gp3` root EBS, auto-stop on idle):** Woken automatically by `media-server-api` (`ec2:StartInstances` via `MEDIA_SERVER_BURST_WORKER_INSTANCE_ID`), pulls the pinned `/<project>/IMAGE_REF` tag from SSM, runs `media-server-transcode-worker` across `worker_cpu_chunk_workers` (`8`) concurrent 10-bit `libx265` pipelines capped at `worker_cpu_ffmpeg_threads` (`4`) threads each (`MEDIA_SERVER_CPU_HEVC_10BIT=true`), publishes `.hls/<hash>/...` to S3 (with S3-backed chunk resume across restarts/Spot stops), and stops itself (`shutdown -h now`) after `worker_idle_exit_secs` (`600s`) idle (`$0` compute while stopped).
- **Private Amazon S3 bucket (`media-server-pilot-media-*`):** Stores the full media library (`90+ GiB`), sidecar subtitles, and burst-transcoded `.hls/<hash>/` outputs. Configured with scoped `PUT` CORS (`allowed_origins = ["https://<public_domain>", ...]`, `expose_headers = ["ETag"]`) so browsers upload `16 MiB` × `4` parallel streams directly to S3, and an optional **Amazon CloudFront (OAC)** distribution (`1 TB/month` free internet egress tier once AWS Support verifies the account).
- **Amazon ECR + GitHub Actions OIDC (`.github/workflows/ecr-release.yml`):** Immutable `sha-<short>` builds pushed keyless via OIDC (`enable_github_oidc = true`, `github_oidc_subjects` supporting GitHub's immutable OIDC claims).
- **AWS Budgets:** Email alerts at `62.5%` (`$25`) and `100%` (`$40`).

> **Region Note:** The active pilot runs in **Hyderabad (`ap-south-2`, AZ `ap-south-2c`)** under Terraform workspace `hyderabad` with `project_name = "media-server-pilot-hyd"` and AWS CLI profile **`ahms-hyd`**. Sydney (`ap-southeast-2`, workspace `default`, profile `ahms-aws-project`) is stopped standby — do not destroy it until Hyderabad is verified and the owner explicitly signs off. `aws-mcp` only accepts `ahms-aws-project` or `default`, so use `ahms-aws-project` with explicit `region_name: "ap-south-2"` for Hyderabad MCP calls.
>
> **Terraform + `aws login` Note:** `hashicorp/aws` does not natively read `~/.aws/config` `login_session` tokens. Export short-term STS env vars before running `terraform plan` / `apply`:
> ```powershell
> aws configure export-credentials --profile ahms-hyd --format env-no-export |
>   ForEach-Object { $k, $v = $_ -split '=', 2; Set-Item -Path "Env:$k" -Value $v }
> ```

## Key Variables (`variables.tf`)

| Variable | Default | Purpose |
|---|---|---|
| `aws_region` | `"ap-south-1"` | Target AWS region (`ap-south-2` for active Hyderabad pilot; `ap-southeast-2` for Sydney standby) |
| `availability_zone` | `""` | Optional AZ override for the public subnet and EC2 nodes (empty = first available AZ; Hyderabad uses `ap-south-2c`). *Local uncommitted change in `main.tf`/`variables.tf`, pending separate infra PR.* |
| `instance_type` | `"t3.small"` | Always-on API/Postgres/Caddy host |
| `cache_ebs_size_gb` | `0` | Dedicated `/opt/media-server/cache` `gp3` volume (`150` on active pilot) |
| `public_domain` | `""` | Subdomain (e.g. `staging.anisparvez.in`) for Caddy Let's Encrypt HTTPS & S3 `PUT` CORS |
| `cloudfront_public_key_pem` | `""` | RSA public key PEM enabling CloudFront OAC signed URLs once AWS Support verifies CloudFront |
| `enable_transcode_worker` | `true` | Provision the auto-waking/auto-stopping burst transcode worker EC2 node |
| `worker_instance_type` | `"c7i.8xlarge"` | Burst worker instance type (`32` Xeon vCPUs, persistent Spot) |
| `worker_use_spot` | `true` | Run burst worker as persistent stoppable EC2 Spot instance |
| `worker_ebs_size_gb` | `20` | Burst worker root `gp3` EBS volume (GiB) |
| `worker_idle_exit_secs` | `600` | Idle seconds before burst worker exits & stops its EC2 instance |
| `worker_cpu_chunk_workers` | `8` | Concurrent FFmpeg chunk workers per job on the burst node |
| `worker_cpu_ffmpeg_threads` | `4` | FFmpeg/x265 threads per CPU chunk worker |
| `github_oidc_subjects` | `[]` | Explicit OIDC `sub` patterns (supports immutable `repo:<owner>@<id>:...` claims) |

## Usage

```powershell
# 1. Authenticate AWS CLI locally & export ephemeral credentials for Terraform
$env:AWS_PROFILE = "ahms-hyd"
aws login --profile $env:AWS_PROFILE --region ap-south-2
$region = aws configure get region --profile $env:AWS_PROFILE
aws configure export-credentials --profile $env:AWS_PROFILE --format env-no-export |
  ForEach-Object { $k, $v = $_ -split '=', 2; Set-Item -Path "Env:$k" -Value $v }

# 2. (Optional, once CloudFront is verified) Generate CloudFront RSA keypair in gitignored secrets/
openssl genrsa -out secrets/cf-private.pem 2048
openssl rsa -pubout -in secrets/cf-private.pem -out secrets/cf-public.pem

# 3. Put non-committed overrides in the workspace tfvars (e.g. hyderabad.tfvars), then init & apply:
cd infra/aws-pilot
terraform init
terraform workspace select hyderabad   # active Hyderabad pilot; Sydney standby is workspace "default"
terraform apply -input=false -var-file="hyderabad.tfvars"

# 4. Build/push via GitHub Actions OIDC (`.github/workflows/ecr-release.yml`) and update SSM + EC2:
aws ssm put-parameter --profile $env:AWS_PROFILE --region $region `
  --name "/media-server-pilot-hyd/IMAGE_REF" --type String --overwrite `
  --value "<ecr_repository_url>:sha-<commit>"

# On EC2 API host via SSM (without recreating EC2 or wiping pgdata):
#   sudo sed -i 's|^MEDIA_SERVER_IMAGE=.*|MEDIA_SERVER_IMAGE=<ecr_repository_url>:sha-<commit>|' /opt/media-server/.env
#   aws ecr get-login-password --region <aws_region> | sudo docker login --username AWS --password-stdin <ecr_registry>
#   cd /opt/media-server && sudo docker compose -f compose.yaml up -d postgres migrate api

# 5. Stop compute overnight or tear down cleanly when finished
# NEVER destroy Sydney workspace "default" until Hyderabad is verified and explicitly signed off.
# Never touch moss-comfyui-host-2x (i-0cd860b5aa0e61cfd) or vol-0aebc09668b6c1f4b.
aws ec2 stop-instances --profile $env:AWS_PROFILE --region $region --instance-ids <ec2_instance_id> <worker_instance_id>
```

> **Worker container healthcheck (PR #62, open / CI green):** the worker shares the API image,
> whose `HEALTHCHECK` probes `http://127.0.0.1:8000/health` even though the worker does not listen on
> `:8000`. The worker container now runs with `--no-healthcheck` and `media-server-worker.service`
> uses `Type=simple`. The live Hyderabad worker was patched; merge PR #62 only with explicit approval.
> Local gitignored `hyderabad.tfvars` and `terraform.tfstate.d/hyderabad/` must not be lost.
