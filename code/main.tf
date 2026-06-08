# Pattern 2a: ArgoCD + Terraform
# Terraform manages: VPC, EKS cluster, IAM roles, MNG, KMS, ArgoCD bootstrap
# ArgoCD manages: Karpenter, LBC, ESO, Kyverno, Calico, observability

################################################################################
# VPC
################################################################################

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.16"

  name = var.cluster_name
  cidr = var.vpc_cidr

  azs             = local.azs
  private_subnets = [for k, v in local.azs : cidrsubnet(var.vpc_cidr, 3, k + 4)] # /19 per AZ
  public_subnets  = [for k, v in local.azs : cidrsubnet(var.vpc_cidr, 8, k)]     # /24 per AZ

  enable_nat_gateway   = true
  single_nat_gateway   = false # HA: one per AZ
  enable_dns_hostnames = true
  enable_dns_support   = true

  # VPC Flow Logs (compliance requirement)
  enable_flow_log                      = true
  create_flow_log_cloudwatch_iam_role  = true
  create_flow_log_cloudwatch_log_group = true
  flow_log_retention_in_days           = 30

  # Gateway endpoints (no cost)
  enable_s3_endpoint       = true # Karpenter AMI, Velero backups
  enable_dynamodb_endpoint = true

  # Tags required for EKS
  public_subnet_tags = {
    "kubernetes.io/role/elb" = 1
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = 1
    "karpenter.sh/discovery"          = var.cluster_name
  }

  tags = var.tags
}

################################################################################
# VPC Endpoints (Private networking)
################################################################################

module "vpc_endpoints" {
  source  = "terraform-aws-modules/vpc/aws//modules/vpc-endpoints"
  version = "~> 5.16"

  vpc_id = module.vpc.vpc_id

  endpoints = {
    s3 = {
      service         = "s3"
      service_type    = "Gateway"
      route_table_ids = module.vpc.private_route_table_ids
      tags            = { Name = "${var.cluster_name}-s3" }
    }
    ecr_api = {
      service             = "ecr.api"
      private_dns_enabled = true
      subnet_ids          = module.vpc.private_subnets
      security_group_ids  = [aws_security_group.vpc_endpoints.id]
    }
    ecr_dkr = {
      service             = "ecr.dkr"
      private_dns_enabled = true
      subnet_ids          = module.vpc.private_subnets
      security_group_ids  = [aws_security_group.vpc_endpoints.id]
    }
    ec2 = {
      service             = "ec2"
      private_dns_enabled = true
      subnet_ids          = module.vpc.private_subnets
      security_group_ids  = [aws_security_group.vpc_endpoints.id]
    }
    sts = {
      service             = "sts"
      private_dns_enabled = true
      subnet_ids          = module.vpc.private_subnets
      security_group_ids  = [aws_security_group.vpc_endpoints.id]
    }
    logs = {
      service             = "logs"
      private_dns_enabled = true
      subnet_ids          = module.vpc.private_subnets
      security_group_ids  = [aws_security_group.vpc_endpoints.id]
    }
    secretsmanager = {
      service             = "secretsmanager"
      private_dns_enabled = true
      subnet_ids          = module.vpc.private_subnets
      security_group_ids  = [aws_security_group.vpc_endpoints.id]
    }
  }

  tags = var.tags
}

resource "aws_security_group" "vpc_endpoints" {
  name_description = "${var.cluster_name}-vpc-endpoints"
  vpc_id           = module.vpc.vpc_id

  ingress {
    description = "HTTPS from VPC"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = merge(var.tags, { Name = "${var.cluster_name}-vpc-endpoints" })
}

################################################################################
# KMS Keys (Compliance: KMS CMK for all encryption)
################################################################################

resource "aws_kms_key" "eks_etcd" {
  description             = "${var.cluster_name} EKS etcd encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = merge(var.tags, { Name = "${var.cluster_name}-eks-etcd" })
}

resource "aws_kms_alias" "eks_etcd" {
  name          = "alias/${var.cluster_name}-eks-etcd"
  target_key_id = aws_kms_key.eks_etcd.key_id
}

resource "aws_kms_key" "ebs" {
  description             = "${var.cluster_name} EBS volume encryption"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  tags = merge(var.tags, { Name = "${var.cluster_name}-ebs" })
}

resource "aws_kms_alias" "ebs" {
  name          = "alias/${var.cluster_name}-ebs"
  target_key_id = aws_kms_key.ebs.key_id
}

################################################################################
# EKS Cluster
################################################################################

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.31"

  cluster_name    = var.cluster_name
  cluster_version = "1.36"

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # Control plane endpoint access
  cluster_endpoint_public_access  = true
  cluster_endpoint_private_access = true

  # Encryption (Compliance: KMS CMK)
  cluster_encryption_config = {
    resources        = ["secrets"]
    provider_key_arn = aws_kms_key.eks_etcd.arn
  }

  # Logging (Compliance: all 5 log types)
  cluster_enabled_log_types = ["api", "audit", "authenticator", "controllerManager", "scheduler"]

  # Pod Identity (IAM model)
  enable_cluster_creator_admin_permissions = true
  enable_pod_identity                      = true

  # EKS Managed Addons
  cluster_addons = {
    vpc-cni = {
      before_compute     = true # Critical Rule 2: REQUIRED
      most_recent        = true
      resolve_conflicts  = "OVERWRITE"
      configuration_values = jsonencode({
        env = {
          ENABLE_PREFIX_DELEGATION = "true"
          WARM_PREFIX_TARGET       = "1"
          WARM_IP_TARGET           = "5"
          MINIMUM_IP_TARGET        = "10"
        }
      })
    }
    kube-proxy = {
      most_recent = true
    }
    coredns = {
      most_recent = true
    }
    eks-pod-identity-agent = {
      before_compute = true # Critical Rule 2: REQUIRED
      most_recent    = true
    }
  }

  # Platform Services MNG (3 nodes, On-Demand, m6i.large)
  eks_managed_node_groups = {
    platform-services = {
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = ["m6i.large"]
      capacity_type  = "ON_DEMAND"

      min_size     = 3
      max_size     = 3
      desired_size = 3

      # Max pods with Prefix Delegation
      kubelet_extra_args = "--max-pods=110"

      # Taint to isolate platform workloads
      taints = [{
        key    = "node-role.kubernetes.io/platform"
        value  = "true"
        effect = "NO_SCHEDULE"
      }]

      labels = {
        "node-role.kubernetes.io/platform" = "true"
        "eks.amazonaws.com/compute-type"   = "managed-node-group"
      }

      # EBS encryption with CMK
      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size = 100
            volume_type = "gp3"
            encrypted   = true
            kms_key_id  = aws_kms_key.ebs.arn
          }
        }
      }

      tags = merge(var.tags, { Name = "${var.cluster_name}-platform-services" })
    }
  }

  tags = var.tags
}

################################################################################
# ArgoCD Bootstrap (Pattern 2a: Terraform installs ArgoCD, then hands off)
################################################################################

resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = "7.7.11" # ArgoCD v3.4.3
  namespace        = "argocd"
  create_namespace = true

  values = [
    yamlencode({
      server = {
        replicas = 3
        service = {
          type = "ClusterIP"
        }
      }
      controller = {
        replicas = 3
      }
      repoServer = {
        replicas = 3
      }
      configs = {
        params = {
          "server.insecure" = true
        }
      }
    })
  ]

  depends_on = [module.eks]
}

################################################################################
# IRSA Roles for Addons (Pattern 2a: Terraform creates IAM, ArgoCD deploys Helm)
################################################################################

# Karpenter
module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "~> 20.31"

  cluster_name = module.eks.cluster_name

  enable_v1_permissions = true

  enable_pod_identity             = true
  create_pod_identity_association = true

  tags = var.tags
}

# AWS Load Balancer Controller
module "aws_lbc_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 1.11"

  name = "${var.cluster_name}-aws-lbc"

  attach_aws_lb_controller_policy = true

  associations = {
    lbc = {
      cluster_name    = module.eks.cluster_name
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
    }
  }

  tags = var.tags
}

# External Secrets Operator
module "eso_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 1.11"

  name = "${var.cluster_name}-external-secrets"

  attach_external_secrets_policy        = true
  external_secrets_ssm_parameter_arns   = ["arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter/*"]
  external_secrets_secrets_manager_arns = ["arn:aws:secretsmanager:${var.region}:${data.aws_caller_identity.current.account_id}:secret:*"]
  external_secrets_kms_key_arns         = [aws_kms_key.eks_etcd.arn]

  associations = {
    eso = {
      cluster_name    = module.eks.cluster_name
      namespace       = "external-secrets"
      service_account = "external-secrets"
    }
  }

  tags = var.tags
}

# Fluent Bit (CloudWatch Logs)
module "fluent_bit_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "~> 1.11"

  name = "${var.cluster_name}-fluent-bit"

  attach_aws_cloudwatch_logs_policy = true

  associations = {
    fluent_bit = {
      cluster_name    = module.eks.cluster_name
      namespace       = "logging"
      service_account = "fluent-bit"
    }
  }

  tags = var.tags
}
