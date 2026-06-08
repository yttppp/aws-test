# Financial Services EKS Platform — Terraform Code

## Overview

Production-ready Terraform code for a multi-tenant Amazon EKS platform serving financial services workloads with PCI-DSS, SOC2, and ISO 27001 compliance requirements.

**Pattern:** 2a (ArgoCD + Terraform)  
**Region:** ap-southeast-1 (Singapore)  
**Scale:** 500-1000 pods, 10 application teams (scaling to 20+)

---

## Quick Start

```bash
# 1. Configure backend
cp configs/backend.hcl.example configs/backend.hcl
# Edit with your S3 bucket details

# 2. Initialize
terraform init -backend-config=configs/backend.hcl

# 3. Plan
terraform plan -out=tfplan

# 4. Apply
terraform apply tfplan
# Expected duration: ~16 minutes

# 5. Configure kubectl
aws eks update-kubeconfig --name financial-services-eks-platform --region ap-southeast-1

# 6. Bootstrap ArgoCD
kubectl apply -f gitops/bootstrap/argocd-projects.yaml
kubectl apply -f gitops/addons/applicationset.yaml
```

---

## Architecture Summary

### Pattern 2a: ArgoCD + Terraform

**Terraform manages:**
- ✅ VPC (subnets, NAT Gateways, VPC endpoints)
- ✅ EKS cluster (control plane, logging, encryption)
- ✅ IAM roles (node role, Pod Identity roles for addons)
- ✅ MNG for platform services (3 nodes, m6i.large)
- ✅ KMS keys (etcd, EBS, Secrets Manager, logs)
- ✅ ArgoCD bootstrap (Helm provider installs ArgoCD)

**ArgoCD manages** (GitOps):
- ✅ Karpenter (NodePools for app workloads)
- ✅ AWS Load Balancer Controller
- ✅ External Secrets Operator
- ✅ Kyverno (policies for PSA, quotas, NetworkPolicies)
- ✅ Calico (NetworkPolicy enforcement)
- ✅ Observability (Prometheus, Grafana, Fluent Bit)

### Key Features

- **Security:** Pod Identity IAM, PSA `restricted`, KMS CMK encryption, audit logging
- **Networking:** Private subnets, VPC CNI Prefix Delegation (110 pods/node), VPC endpoints
- **Cost:** Karpenter + Spot (80% capacity) = 20-30% savings, consolidation enabled
- **Compliance:** PCI-DSS, SOC2, ISO 27001 controls implemented
- **Multi-tenancy:** Automated onboarding (Kyverno generate policies)

---

## Project Structure

```
code/
├── main.tf                    # EKS cluster + GitOps Bridge
├── variables.tf               # Input variables
├── outputs.tf                 # Cluster endpoints, ARN
├── versions.tf                # Provider versions
├── providers.tf               # AWS, Helm, Kubectl providers
├── data.tf                    # Data sources (AZs, AMI, etc.)
├── locals.tf                  # Local values
├── modules/
│   ├── eks-cluster/           # Wraps terraform-aws-modules/eks
│   ├── eks-gitops-bridge/     # ArgoCD bootstrap + metadata
│   └── custom-addons/         # Kyverno policies, tenant templates
├── configs/
│   ├── backend.hcl.example    # S3 backend config template
│   ├── cluster.yaml           # Cluster configuration
│   ├── compute.yaml           # Karpenter, MNG configuration
│   └── addons.yaml            # Addon versions and settings
├── gitops/
│   ├── addons/
│   │   └── applicationset.yaml        # Karpenter, LBC, ESO, Kyverno, Calico
│   ├── custom-addons/
│   │   └── applicationset.yaml        # Observability stack
│   ├── bootstrap/
│   │   └── argocd-projects.yaml       # ArgoCD AppProjects
│   └── tenants/
│       └── applicationset.yaml        # Tenant namespace templates
├── scripts/
│   └── validate_project.sh    # Pre-deployment validation
└── validation-checklist.md    # 13-item completion checklist
```

---

## Prerequisites

### Tools

- **Terraform** >= 1.14.5 (HashiCorp, NOT OpenTofu — Critical Rule 11)
- **AWS CLI** >= 2.x
- **kubectl** >= 1.36
- **helm** >= 3.17

```bash
# Verify versions
terraform version  # Must show "Terraform v1.14.5+", NOT OpenTofu
aws --version
kubectl version --client
helm version
```

### AWS Permissions

IAM permissions required for deployment:

- `eks:*` (create/update cluster)
- `ec2:*` (VPC, subnets, Security Groups)
- `iam:*` (roles, policies for Pod Identity, IRSA)
- `kms:*` (create/manage KMS keys)
- `logs:*` (CloudWatch log groups)
- `s3:*` (Velero backup bucket)

**Recommended:** Use a dedicated IAM role for Terraform with admin permissions in the EKS account.

### AWS Resources (Pre-Existing)

- **S3 bucket** for Terraform state (with versioning, encryption)
- **DynamoDB table** for state locking
- **Route53 hosted zone** (optional, for custom domains)

---

## Deployment

### Step 1: Configure Backend

```bash
cp configs/backend.hcl.example configs/backend.hcl
```

Edit `configs/backend.hcl`:
```hcl
bucket         = "your-terraform-state-bucket"
key            = "financial-services-eks-platform/terraform.tfstate"
region         = "ap-southeast-1"
dynamodb_table = "terraform-state-locks"
encrypt        = true
```

### Step 2: Customize Variables

Create `terraform.tfvars`:
```hcl
aws_account_id = "123456789012"
cluster_name   = "financial-services-eks-platform"
region         = "ap-southeast-1"
vpc_cidr       = "10.100.0.0/16"

# Tags (required for compliance)
tags = {
  Environment = "production"
  Project     = "financial-services-eks-platform"
  ManagedBy   = "terraform"
  Compliance  = "PCI-DSS,SOC2,ISO27001"
}
```

### Step 3: Initialize

```bash
terraform init -backend-config=configs/backend.hcl
terraform fmt -recursive
terraform validate
```

### Step 4: Plan

```bash
terraform plan -out=tfplan

# Review output, verify:
# - VPC with /16 CIDR, 3 private subnets (/19 each)
# - EKS cluster 1.36 with Pod Identity enabled
# - KMS keys for etcd, EBS, logs
# - MNG with 3 m6i.large nodes
# - VPC endpoints (S3, ECR, Secrets Manager, STS, CloudWatch, EC2)
# - IRSA roles for addons
```

### Step 5: Apply

```bash
terraform apply tfplan

# Expected output:
# - 50-60 resources created
# - Duration: ~16 minutes
# - Outputs: cluster_endpoint, cluster_arn, cluster_name
```

### Step 6: Configure kubectl

```bash
aws eks update-kubeconfig \
  --name financial-services-eks-platform \
  --region ap-southeast-1 \
  --alias fin-svc-prod

# Verify
kubectl get nodes
# Expected: 3 nodes (platform MNG), Ready status
```

### Step 7: Bootstrap ArgoCD

```bash
# Wait for ArgoCD pods to be Ready (installed by Terraform Helm provider)
kubectl wait --for=condition=Ready pods -l app.kubernetes.io/name=argocd-server -n argocd --timeout=5m

# Apply ArgoCD configuration
kubectl apply -f gitops/bootstrap/argocd-projects.yaml
kubectl apply -f gitops/addons/applicationset.yaml
kubectl apply -f gitops/custom-addons/applicationset.yaml

# Watch ArgoCD sync addons
kubectl get applications -n argocd -w

# Expected applications:
# - karpenter (Synced, Healthy)
# - aws-load-balancer-controller (Synced, Healthy)
# - external-secrets-operator (Synced, Healthy)
# - kyverno (Synced, Healthy)
# - calico (Synced, Healthy)
# - prometheus (Synced, Healthy)
# - fluent-bit (Synced, Healthy)
```

---

## Validation

See [validation-checklist.md](validation-checklist.md) for the complete 13-item checklist.

### Quick Health Check

```bash
# Cluster accessible
kubectl cluster-info

# All nodes Ready
kubectl get nodes

# Core addons running
kubectl get pods -A | grep -E "(karpenter|aws-load-balancer|external-secrets|kyverno|calico)"

# ArgoCD applications synced
kubectl get applications -n argocd -o wide
```

### Security Validation

```bash
# Pod Identity enabled
aws eks describe-cluster \
  --name financial-services-eks-platform \
  --region ap-southeast-1 \
  --query 'cluster.podIdentityConfig'

# KMS encryption enabled
aws eks describe-cluster \
  --name financial-services-eks-platform \
  --region ap-southeast-1 \
  --query 'cluster.encryptionConfig'

# Control plane logging enabled
aws eks describe-cluster \
  --name financial-services-eks-platform \
  --region ap-southeast-1 \
  --query 'cluster.logging'
```

---

## Operations

### Scaling

**Add Karpenter capacity:**

Edit `gitops/addons/karpenter/nodepool.yaml`:
```yaml
spec:
  limits:
    cpu: "1000"  # Increase from default
    memory: "2000Gi"
```

Commit and push → ArgoCD syncs automatically.

**Add MNG capacity** (not recommended, use Karpenter):

Edit `main.tf`:
```hcl
platform_services = {
  desired_size = 5  # Increase from 3
  # ...
}
```

Run `terraform apply`.

### Upgrades

**EKS version upgrade** (e.g., 1.36 → 1.37):

1. Test in dev/staging first
2. Update `cluster_version` in `terraform.tfvars`
3. Run `terraform plan` (control plane upgrade, ~15 min)
4. Run `terraform apply`
5. Update Karpenter NodePools (edit `gitops/addons/karpenter/nodepool.yaml`, set `kubernetesVersion: "1.37"`)
6. Karpenter drifts nodes automatically (~30-60 min)
7. Update MNG (Terraform triggers rolling update)

**Addon upgrades:**

Edit Helm chart versions in `gitops/addons/applicationset.yaml` → commit → push → ArgoCD syncs.

### Backups

**Velero** (configured by ArgoCD):

```bash
# List backups
velero backup get

# Create on-demand backup
velero backup create manual-backup-$(date +%Y%m%d) --wait

# Restore from backup
velero restore create --from-backup <backup-name> --wait
```

**Hourly automated backups** configured via Velero schedule (30-day retention).

### Monitoring

**Prometheus dashboards:**

```bash
kubectl port-forward -n monitoring svc/prometheus-server 9090:80
# Open http://localhost:9090
```

**Grafana dashboards:**

```bash
kubectl port-forward -n monitoring svc/grafana 3000:80
# Open http://localhost:3000
# Default credentials: admin / <retrieve-from-secret>
```

**CloudWatch logs:**

```bash
# EKS control plane logs
aws logs tail /aws/eks/financial-services-eks-platform/cluster --follow

# Application logs
aws logs tail /aws/eks/financial-services-eks-platform/application --follow
```

---

## Troubleshooting

### Issue: Terraform Plan Takes >2 Minutes

**Cause:** Using OpenTofu instead of HashiCorp Terraform (Critical Rule 11 violation)

**Fix:**
```bash
terraform version
# Must show "Terraform v1.14.5+" NOT "OpenTofu"
# If OpenTofu: uninstall and install HashiCorp Terraform
```

### Issue: Nodes Fail with "NetworkPluginNotReady"

**Cause:** VPC CNI not configured with `before_compute = true` (Critical Rule 2)

**Fix:** Verify in `main.tf`:
```hcl
cluster_addons = {
  vpc-cni = {
    before_compute = true  # REQUIRED
    # ...
  }
}
```

### Issue: ArgoCD Applications Stuck in "Unknown"

**Cause:** Destination server using `https://kubernetes.default.svc` instead of cluster ARN (Critical Rule 10)

**Fix:** Update `gitops/addons/applicationset.yaml`:
```yaml
destination:
  server: arn:aws:eks:ap-southeast-1:123456789012:cluster/financial-services-eks-platform
```

### Issue: Karpenter Not Provisioning Nodes

**Debug:**
```bash
# Check Karpenter logs
kubectl logs -n karpenter -l app.kubernetes.io/name=karpenter -f

# Check NodePool status
kubectl get nodepools -o yaml

# Check pending pods
kubectl get pods -A --field-selector=status.phase=Pending
```

**Common causes:**
- IRSA role missing EC2 permissions (check CloudTrail for `AccessDenied`)
- NodePool limits reached (check `spec.limits`)
- Subnet IP exhaustion (check VPC CNI metrics)

---

## Cost Estimation

**Monthly costs** (ap-southeast-1 pricing):

| Component | Configuration | Monthly Cost |
|-----------|--------------|--------------|
| **EKS control plane** | 1 cluster | $73 |
| **MNG (platform)** | 3× m6i.large On-Demand | $210 |
| **Karpenter nodes (apps)** | ~15 nodes (80% Spot, 20% On-Demand), m6i.2xlarge avg | $850 (with Spot savings) |
| **NAT Gateway** | 3× NAT GW (one per AZ) | $108 + data processing |
| **VPC endpoints** | 6× interface endpoints | $42 |
| **EBS volumes** | gp3, ~2 TB total | $160 |
| **CloudWatch Logs** | 50 GB/day, 30-day retention | $100 |
| **KMS keys** | 5× CMK | $5 |
| **S3 (Velero backups)** | 1.5 TB, 30-day retention | $35 |
| **TOTAL** | | **~$1,583/month** |

**Baseline without workloads:** ~$600/month (control plane, MNG, VPC)

**Savings opportunities:**
- Karpenter consolidation: 20-30% reduction during off-peak
- Spot instances: 60-90% discount vs On-Demand (already included above)
- Graviton migration (future): additional 20-30% savings

---

## Compliance

### PCI-DSS v4.0

- **Req 1.2.1:** NetworkPolicies enforced (Calico + Kyverno)
- **Req 2.2:** PSA `restricted` mode (Kyverno validates)
- **Req 3.5:** KMS CMK encryption (etcd, EBS, logs)
- **Req 7.1:** Least privilege IAM (Pod Identity per workload)
- **Req 10.1:** Audit logging (EKS control plane → CloudWatch, 30-day retention)

### SOC2 Type II

- **CC6.1:** Access control (Pod Identity, RBAC)
- **CC6.6:** Encryption (KMS CMK all data at rest)
- **CC8.1:** Change management (GitOps via ArgoCD, Terraform state)

### ISO 27001

- **A.9:** Access control (Pod Identity, namespace RBAC)
- **A.10:** Cryptography (KMS CMK)
- **A.12:** Ops security (Kyverno policies, PSA)

---

## Support

**Questions?**
- Platform team: #platform-engineering (Slack)
- Security: #security (Slack)
- On-call: PagerDuty rotation

**Documentation:**
- Design docs: `../design/README.md`
- ADRs: `../design/architecture/architecture-decision-records/`
- Validation: `validation-checklist.md`

---

**Generated:** 2026-06-08  
**Pattern:** 2a (ArgoCD + Terraform)  
**Status:** 🚧 Scaffold complete — customize `configs/*.yaml` before deployment
