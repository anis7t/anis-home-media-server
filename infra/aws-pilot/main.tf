data "aws_caller_identity" "current" {}

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023*-kernel-*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

resource "random_id" "suffix" {
  byte_length = 4
}

resource "random_password" "postgres" {
  length  = 28
  special = false
}

resource "random_password" "app_secret" {
  length  = 48
  special = false
}

# -----------------------------------------------------------------------------
# Networking (single public subnet, zero NAT Gateway cost)
# -----------------------------------------------------------------------------

resource "aws_vpc" "pilot" {
  cidr_block           = "10.42.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "${var.project_name}-vpc"
  }
}

resource "aws_internet_gateway" "pilot" {
  vpc_id = aws_vpc.pilot.id

  tags = {
    Name = "${var.project_name}-igw"
  }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.pilot.id
  cidr_block              = "10.42.1.0/24"
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true

  tags = {
    Name = "${var.project_name}-public-a"
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.pilot.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.pilot.id
  }

  tags = {
    Name = "${var.project_name}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_security_group" "api" {
  name        = "${var.project_name}-api-sg"
  description = "Allow HTTP/HTTPS ingress to Caddy on the pilot host"
  vpc_id      = aws_vpc.pilot.id

  ingress {
    description = "HTTP (ACME / redirect)"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "HTTPS"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  dynamic "ingress" {
    for_each = length(var.ssh_cidr_blocks) > 0 ? [1] : []
    content {
      description = "Optional restricted SSH"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = var.ssh_cidr_blocks
    }
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle {
    ignore_changes = [ingress]
  }
}

# -----------------------------------------------------------------------------
# Amazon S3 (~180 GB Media Library) + CloudFront OAC (1 TB/mo free egress)
# -----------------------------------------------------------------------------

resource "aws_s3_bucket" "media" {
  bucket = "${var.project_name}-media-${random_id.suffix.hex}"
}

resource "aws_s3_bucket_public_access_block" "media" {
  bucket                  = aws_s3_bucket.media.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "media" {
  bucket = aws_s3_bucket.media.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_versioning" "media" {
  bucket = aws_s3_bucket.media.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "media" {
  bucket = aws_s3_bucket.media.id

  rule {
    id     = "abort-incomplete-multipart-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  rule {
    id     = "expire-noncurrent-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 7
    }
  }
}

resource "aws_s3_bucket_cors_configuration" "media" {
  bucket = aws_s3_bucket.media.id

  cors_rule {
    allowed_headers = ["Range", "Origin", "Accept", "Content-Type"]
    allowed_methods = ["GET", "HEAD"]
    allowed_origins = ["*"]
    expose_headers  = ["Content-Length", "Content-Range", "Accept-Ranges"]
    max_age_seconds = 3600
  }

  cors_rule {
    allowed_headers = ["*"]
    allowed_methods = ["PUT"]
    allowed_origins = compact([
      var.public_domain != "" ? "https://${var.public_domain}" : "",
      "http://localhost:5173",
      "http://127.0.0.1:8000",
    ])
    expose_headers  = ["ETag"]
    max_age_seconds = 3600
  }
}

resource "aws_cloudfront_origin_access_control" "media" {
  count                             = var.cloudfront_public_key_pem != "" ? 1 : 0
  name                              = "${var.project_name}-s3-oac"
  description                       = "OAC for private media S3 bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_public_key" "media" {
  count       = var.cloudfront_public_key_pem != "" ? 1 : 0
  name        = "${var.project_name}-signing-key-${random_id.suffix.hex}"
  encoded_key = var.cloudfront_public_key_pem
}

resource "aws_cloudfront_key_group" "media" {
  count = var.cloudfront_public_key_pem != "" ? 1 : 0
  name  = "${var.project_name}-key-group"
  items = [aws_cloudfront_public_key.media[0].id]
}

data "aws_cloudfront_cache_policy" "caching_optimized" {
  name = "Managed-CachingOptimized"
}

data "aws_cloudfront_origin_request_policy" "cors_s3" {
  name = "Managed-CORS-S3Origin"
}

data "aws_cloudfront_response_headers_policy" "cors" {
  name = "Managed-CORS-With-Preflight"
}

resource "aws_cloudfront_distribution" "media" {
  count               = var.cloudfront_public_key_pem != "" ? 1 : 0
  enabled             = true
  comment             = "Media Server pilot S3 media delivery"
  price_class         = "PriceClass_200"
  default_root_object = ""

  origin {
    domain_name              = aws_s3_bucket.media.bucket_regional_domain_name
    origin_id                = "s3-media"
    origin_access_control_id = aws_cloudfront_origin_access_control.media[0].id
  }

  default_cache_behavior {
    target_origin_id           = "s3-media"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD", "OPTIONS"]
    cached_methods             = ["GET", "HEAD", "OPTIONS"]
    compress                   = false
    cache_policy_id            = data.aws_cloudfront_cache_policy.caching_optimized.id
    origin_request_policy_id   = data.aws_cloudfront_origin_request_policy.cors_s3.id
    response_headers_policy_id = data.aws_cloudfront_response_headers_policy.cors.id
    trusted_key_groups         = [aws_cloudfront_key_group.media[0].id]
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

data "aws_iam_policy_document" "media_bucket_policy" {
  dynamic "statement" {
    for_each = var.cloudfront_public_key_pem != "" ? [1] : []
    content {
      sid     = "AllowCloudFrontOACRead"
      effect  = "Allow"
      actions = ["s3:GetObject"]

      resources = ["${aws_s3_bucket.media.arn}/*"]

      principals {
        type        = "Service"
        identifiers = ["cloudfront.amazonaws.com"]
      }

      condition {
        test     = "StringEquals"
        variable = "AWS:SourceArn"
        values   = [aws_cloudfront_distribution.media[0].arn]
      }

      condition {
        test     = "StringEquals"
        variable = "AWS:SourceAccount"
        values   = [data.aws_caller_identity.current.account_id]
      }
    }
  }

  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]

    resources = [
      aws_s3_bucket.media.arn,
      "${aws_s3_bucket.media.arn}/*",
    ]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "media" {
  bucket = aws_s3_bucket.media.id
  policy = data.aws_iam_policy_document.media_bucket_policy.json
}

# -----------------------------------------------------------------------------
# ECR, Logs & SSM Secrets
# -----------------------------------------------------------------------------

resource "aws_ecr_repository" "api" {
  name                 = var.project_name
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "api" {
  repository = aws_ecr_repository.api.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged images after 3 days"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 3
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep last 5 tagged images"
        selection = {
          tagStatus     = "tagged"
          tagPrefixList = ["sha-", "v"]
          countType     = "imageCountMoreThan"
          countNumber   = 5
        }
        action = { type = "expire" }
      }
    ]
  })
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/${var.project_name}/api"
  retention_in_days = 14
}

resource "aws_cloudwatch_log_group" "worker" {
  count             = var.enable_transcode_worker ? 1 : 0
  name              = "/${var.project_name}/worker"
  retention_in_days = 14
}

resource "aws_ssm_parameter" "postgres_password" {
  name  = "/${var.project_name}/POSTGRES_PASSWORD"
  type  = "SecureString"
  value = random_password.postgres.result
}

resource "aws_ssm_parameter" "app_secret" {
  name  = "/${var.project_name}/MEDIA_SERVER_SECRET"
  type  = "SecureString"
  value = random_password.app_secret.result
}

resource "aws_ssm_parameter" "image_ref" {
  name  = "/${var.project_name}/IMAGE_REF"
  type  = "String"
  value = var.image_ref != "" ? var.image_ref : "${aws_ecr_repository.api.repository_url}:sha-placeholder"

  lifecycle {
    ignore_changes = [value]
  }
}

# -----------------------------------------------------------------------------
# AWS Budgets ($100 credit protection)
# -----------------------------------------------------------------------------

resource "aws_budgets_budget" "monthly_credit_guard" {
  count        = length(var.budget_alert_emails) > 0 ? 1 : 0
  name         = "${var.project_name}-monthly-guard"
  budget_type  = "COST"
  limit_amount = var.monthly_budget_usd
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 62.5
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = var.budget_alert_emails
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = var.budget_alert_emails
  }
}

# -----------------------------------------------------------------------------
# IAM Role & EC2 Compute (replicas = 1)
# -----------------------------------------------------------------------------

resource "aws_iam_role" "ec2_pilot" {
  name = "${var.project_name}-ec2-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.ec2_pilot.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "ec2_pilot_access" {
  name = "${var.project_name}-ec2-inline"
  role = aws_iam_role.ec2_pilot.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [aws_s3_bucket.media.arn]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = ["${aws_s3_bucket.media.arn}/*"]
      },
      {
        Effect = "Allow"
        Action = [
          "ecr:GetAuthorizationToken",
          "ecr:BatchGetImage",
          "ecr:GetDownloadUrlForLayer",
          "ecr:BatchCheckLayerAvailability"
        ]
        Resource = ["*"]
      },
      {
        Effect = "Allow"
        Action = ["ssm:GetParameter"]
        Resource = [
          aws_ssm_parameter.postgres_password.arn,
          aws_ssm_parameter.app_secret.arn
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:DescribeLogStreams", "logs:PutLogEvents"]
        Resource = ["${aws_cloudwatch_log_group.api.arn}:*"]
      }
    ]
  })
}

resource "aws_iam_instance_profile" "ec2_pilot" {
  name = "${var.project_name}-ec2-profile"
  role = aws_iam_role.ec2_pilot.name
}

resource "aws_instance" "api" {
  ami                         = data.aws_ami.al2023.id
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.api.id]
  iam_instance_profile        = aws_iam_instance_profile.ec2_pilot.name
  associate_public_ip_address = true

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
    # Docker bridge networking adds one network hop between the `api` container and IMDSv2.
    http_put_response_hop_limit = 2
  }

  credit_specification {
    cpu_credits = "standard"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.ebs_size_gb
    encrypted             = true
    delete_on_termination = true
  }

  volume_tags = {
    Name = "${var.project_name}-root"
  }

  user_data_replace_on_change = false

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    aws_region               = var.aws_region
    project_name             = var.project_name
    ecr_repository_url       = aws_ecr_repository.api.repository_url
    image_ref                = var.image_ref != "" ? var.image_ref : "${aws_ecr_repository.api.repository_url}:sha-placeholder"
    s3_bucket                = aws_s3_bucket.media.bucket
    cloudfront_domain        = var.cloudfront_public_key_pem != "" ? aws_cloudfront_distribution.media[0].domain_name : ""
    cloudfront_key_pair_id   = var.cloudfront_public_key_pem != "" ? aws_cloudfront_public_key.media[0].id : ""
    public_domain            = var.public_domain
    postgres_param_name      = aws_ssm_parameter.postgres_password.name
    app_secret_param_name    = aws_ssm_parameter.app_secret.name
    run_transcode_worker     = var.enable_transcode_worker ? "false" : "true"
    burst_worker_instance_id = ""
  })

  tags = {
    Name = "${var.project_name}-host"
  }
}

resource "aws_eip" "api" {
  instance = aws_instance.api.id
  domain   = "vpc"

  tags = {
    Name = "${var.project_name}-eip"
  }
}

resource "aws_ebs_volume" "cache" {
  count             = var.cache_ebs_size_gb > 0 ? 1 : 0
  availability_zone = aws_instance.api.availability_zone
  size              = var.cache_ebs_size_gb
  type              = "gp3"
  encrypted         = true

  tags = {
    Name = "${var.project_name}-cache"
  }
}

resource "aws_volume_attachment" "cache" {
  count       = var.cache_ebs_size_gb > 0 ? 1 : 0
  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.cache[0].id
  instance_id = aws_instance.api.id
}

# -----------------------------------------------------------------------------
# Dedicated Burst Transcode Worker Microservice (c7i.2xlarge, on-demand auto-stop)
# -----------------------------------------------------------------------------

resource "aws_security_group" "worker" {
  count       = var.enable_transcode_worker ? 1 : 0
  name        = "${var.project_name}-worker-sg"
  description = "Egress-only security group for the dedicated transcode worker"
  vpc_id      = aws_vpc.pilot.id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle {
    ignore_changes = [ingress]
  }
}

resource "aws_vpc_security_group_ingress_rule" "postgres_from_worker" {
  count                        = var.enable_transcode_worker ? 1 : 0
  security_group_id            = aws_security_group.api.id
  referenced_security_group_id = aws_security_group.worker[0].id
  from_port                    = 5432
  to_port                      = 5432
  ip_protocol                  = "tcp"
  description                  = "Allow dedicated transcode worker to claim jobs in Postgres"
}

resource "aws_iam_role" "worker" {
  count = var.enable_transcode_worker ? 1 : 0
  name  = "${var.project_name}-worker-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "worker_ssm_core" {
  count      = var.enable_transcode_worker ? 1 : 0
  role       = aws_iam_role.worker[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "worker_access" {
  count = var.enable_transcode_worker ? 1 : 0
  name  = "${var.project_name}-worker-inline"
  role  = aws_iam_role.worker[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [aws_s3_bucket.media.arn]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = ["${aws_s3_bucket.media.arn}/*"]
      },
      {
        Effect = "Allow"
        Action = [
          "ecr:GetAuthorizationToken",
          "ecr:BatchGetImage",
          "ecr:GetDownloadUrlForLayer",
          "ecr:BatchCheckLayerAvailability"
        ]
        Resource = ["*"]
      },
      {
        Effect = "Allow"
        Action = ["ssm:GetParameter"]
        Resource = [
          aws_ssm_parameter.postgres_password.arn,
          aws_ssm_parameter.image_ref.arn
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:DescribeLogStreams", "logs:PutLogEvents"]
        Resource = ["${aws_cloudwatch_log_group.worker[0].arn}:*"]
      }
    ]
  })
}

resource "aws_iam_instance_profile" "worker" {
  count = var.enable_transcode_worker ? 1 : 0
  name  = "${var.project_name}-worker-profile"
  role  = aws_iam_role.worker[0].name
}

resource "aws_instance" "worker" {
  count                                = var.enable_transcode_worker ? 1 : 0
  ami                                  = data.aws_ami.al2023.id
  instance_type                        = var.worker_instance_type
  subnet_id                            = aws_subnet.public.id
  vpc_security_group_ids               = [aws_security_group.worker[0].id]
  iam_instance_profile                 = aws_iam_instance_profile.worker[0].name
  associate_public_ip_address          = true
  instance_initiated_shutdown_behavior = var.worker_use_spot ? null : "stop"

  dynamic "instance_market_options" {
    for_each = var.worker_use_spot ? [1] : []
    content {
      market_type = "spot"
      spot_options {
        spot_instance_type             = "persistent"
        instance_interruption_behavior = "stop"
      }
    }
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.worker_ebs_size_gb
    encrypted             = true
    delete_on_termination = true
  }

  volume_tags = {
    Name = "${var.project_name}-worker-root"
  }

  user_data_replace_on_change = true

  user_data = templatefile("${path.module}/worker_user_data.sh.tftpl", {
    aws_region                = var.aws_region
    project_name              = var.project_name
    ecr_repository_url        = aws_ecr_repository.api.repository_url
    s3_bucket                 = aws_s3_bucket.media.bucket
    cloudfront_domain         = var.cloudfront_public_key_pem != "" ? aws_cloudfront_distribution.media[0].domain_name : ""
    cloudfront_key_pair_id    = var.cloudfront_public_key_pem != "" ? aws_cloudfront_public_key.media[0].id : ""
    api_private_ip            = aws_instance.api.private_ip
    postgres_param_name       = aws_ssm_parameter.postgres_password.name
    image_ref_param_name      = aws_ssm_parameter.image_ref.name
    worker_idle_exit_secs     = var.worker_idle_exit_secs
    worker_cpu_chunk_workers  = var.worker_cpu_chunk_workers
    worker_cpu_ffmpeg_threads = var.worker_cpu_ffmpeg_threads
  })

  tags = {
    Name = "${var.project_name}-worker"
  }
}

resource "aws_iam_role_policy" "ec2_pilot_worker_wake" {
  count = var.enable_transcode_worker ? 1 : 0
  name  = "${var.project_name}-ec2-worker-wake"
  role  = aws_iam_role.ec2_pilot.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["ec2:StartInstances"]
        Resource = [aws_instance.worker[0].arn]
      },
      {
        Effect   = "Allow"
        Action   = ["ec2:DescribeInstances"]
        Resource = ["*"]
      }
    ]
  })
}

# -----------------------------------------------------------------------------
# Optional GitHub Actions OIDC IAM Role (zero static keys in GitHub Secrets)
# -----------------------------------------------------------------------------

resource "aws_iam_openid_connect_provider" "github" {
  count           = var.enable_github_oidc ? 1 : 0
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1", "1c58a3a8518e8759bf075b76b750d4f2df264fcd"]
}

resource "aws_iam_role" "github_actions" {
  count = var.enable_github_oidc ? 1 : 0
  name  = "${var.project_name}-github-ecr-push"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = aws_iam_openid_connect_provider.github[0].arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        }
        StringLike = {
          "token.actions.githubusercontent.com:sub" = length(var.github_oidc_subjects) > 0 ? var.github_oidc_subjects : ["repo:${var.github_repo}:ref:refs/heads/main"]
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "github_ecr_push" {
  count = var.enable_github_oidc ? 1 : 0
  name  = "${var.project_name}-github-ecr-policy"
  role  = aws_iam_role.github_actions[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = ["*"]
      },
      {
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:BatchGetImage",
          "ecr:CompleteLayerUpload",
          "ecr:DescribeImages",
          "ecr:GetDownloadUrlForLayer",
          "ecr:InitiateLayerUpload",
          "ecr:PutImage",
          "ecr:UploadLayerPart"
        ]
        Resource = [aws_ecr_repository.api.arn]
      },
      {
        Effect   = "Allow"
        Action   = ["ssm:PutParameter"]
        Resource = [aws_ssm_parameter.image_ref.arn]
      },
      {
        Effect = "Allow"
        Action = ["ssm:SendCommand"]
        Resource = [
          aws_instance.api.arn,
          "arn:aws:ssm:${var.aws_region}::document/AWS-RunShellScript"
        ]
      },
      {
        Effect = "Allow"
        Action = [
          "ssm:GetCommandInvocation",
          "ec2:DescribeInstances"
        ]
        Resource = ["*"]
      }
    ]
  })
}
