output "ec2_public_ip" {
  description = "Elastic IP of the pilot host."
  value       = aws_eip.api.public_ip
}

output "ec2_instance_id" {
  description = "EC2 instance ID (for aws ssm start-session or stop/start to save credits)."
  value       = aws_instance.api.id
}

output "s3_media_bucket" {
  description = "Private Amazon S3 bucket for the ~180 GB media library."
  value       = aws_s3_bucket.media.bucket
}

output "cloudfront_domain" {
  description = "CloudFront distribution domain delivering signed S3 media (null until cloudfront_public_key_pem is set)."
  value       = var.cloudfront_public_key_pem != "" ? aws_cloudfront_distribution.media[0].domain_name : null
}

output "cloudfront_key_pair_id" {
  description = "CloudFront Public Key ID (set as MEDIA_SERVER_CLOUDFRONT_KEY_PAIR_ID when signing is enabled)."
  value       = var.cloudfront_public_key_pem != "" ? aws_cloudfront_public_key.media[0].id : null
}

output "ecr_repository_url" {
  description = "Amazon ECR repository URL for immutable image digests."
  value       = aws_ecr_repository.api.repository_url
}

output "github_oidc_role_arn" {
  description = "IAM Role ARN for GitHub Actions OIDC image pushes."
  value       = var.enable_github_oidc ? aws_iam_role.github_actions[0].arn : null
}

output "cache_ebs_volume_id" {
  description = "Dedicated /cache EBS volume ID (null when cache_ebs_size_gb = 0)."
  value       = var.cache_ebs_size_gb > 0 ? aws_ebs_volume.cache[0].id : null
}

output "worker_instance_id" {
  description = "Dedicated burst transcode worker EC2 instance ID (null when enable_transcode_worker = false)."
  value       = var.enable_transcode_worker ? aws_instance.worker[0].id : null
}
