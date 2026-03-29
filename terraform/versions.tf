terraform {
  required_version = ">= 1.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

# Primary stack region
provider "aws" {
  region = "us-east-2"
}

# CloudFront custom TLS: ACM certificates MUST live in us-east-1 (AWS requirement).
# If use_custom_domain is false, nothing uses this provider.
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
}
