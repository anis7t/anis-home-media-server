variable "aws_region" {
  description = "AWS region for the staging pilot (default Mumbai ap-south-1)."
  type        = string
  default     = "ap-south-1"
}

variable "project_name" {
  description = "Resource name prefix."
  type        = string
  default     = "media-server-pilot"
}

variable "instance_type" {
  description = "Single-node EC2 instance type (linux/amd64)."
  type        = string
  default     = "t3.small"
}

variable "ebs_size_gb" {
  description = "Root gp3 EBS size in GiB for OS, Docker images, and Postgres."
  type        = number
  default     = 40
}

variable "cache_ebs_size_gb" {
  description = "Optional dedicated gp3 EBS volume size in GiB for /opt/media-server/cache (0 disables separate cache volume)."
  type        = number
  default     = 0
}

variable "image_ref" {
  description = "Immutable container image reference (e.g. <ecr-url>@sha256:...)."
  type        = string
  default     = ""
}

variable "public_domain" {
  description = "Optional public domain pointed at the EC2 Elastic IP for automatic Caddy HTTPS."
  type        = string
  default     = ""
}

variable "cloudfront_public_key_pem" {
  description = "Optional RSA public key PEM for CloudFront signed URLs (recommended for private media)."
  type        = string
  default     = ""
}

variable "monthly_budget_usd" {
  description = "Monthly AWS Budget limit in USD to protect the $100 credit balance."
  type        = string
  default     = "40"
}

variable "budget_alert_emails" {
  description = "Email addresses notified at 62.5% ($25) and 100% ($40) of the monthly budget."
  type        = list(string)
  default     = []
}

variable "ssh_cidr_blocks" {
  description = "Optional CIDR blocks allowed for SSH (port 22). Leave empty to use AWS SSM Session Manager only."
  type        = list(string)
  default     = []
}

variable "enable_github_oidc" {
  description = "Create a GitHub Actions OIDC IAM role scoped to github_repo for ECR image pushes."
  type        = bool
  default     = true
}

variable "github_repo" {
  description = "GitHub repository allowed to assume the ECR push role via OIDC."
  type        = string
  default     = "anis7t/anis-home-media-server"
}

variable "github_oidc_subjects" {
  description = "Optional explicit GitHub OIDC sub patterns (supports immutable subject claims). Defaults to repo:<github_repo>:ref:refs/heads/main."
  type        = list(string)
  default     = []
}

variable "enable_transcode_worker" {
  description = "Provision an on-demand high-CPU burst EC2 worker running media-server-transcode-worker."
  type        = bool
  default     = true
}

variable "worker_instance_type" {
  description = "EC2 instance type for the burst transcode worker (linux/amd64)."
  type        = string
  default     = "c7i.8xlarge"
}

variable "worker_use_spot" {
  description = "Run the burst transcode worker as a persistent stoppable EC2 Spot instance."
  type        = bool
  default     = true
}

variable "worker_ebs_size_gb" {
  description = "Root gp3 EBS size in GiB for the burst transcode worker."
  type        = number
  default     = 20
}

variable "worker_idle_exit_secs" {
  description = "Idle seconds before the burst worker container exits and stops its EC2 instance."
  type        = number
  default     = 600
}

variable "worker_cpu_chunk_workers" {
  description = "Concurrent FFmpeg chunk workers on CPU-only multi-core worker nodes."
  type        = number
  default     = 8
}

variable "worker_cpu_ffmpeg_threads" {
  description = "FFmpeg/x265 threads per CPU chunk worker (e.g., 4 threads x 8 workers = 32 vCPUs on c7i.8xlarge)."
  type        = number
  default     = 4
}
