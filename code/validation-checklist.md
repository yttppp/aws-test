# Validation Checklist — Financial Services EKS Platform

## Completion Status

This checklist tracks the 13 mandatory items from the eks-build skill. All must be ✅ before `terraform apply`.

### Core Requirements

- [x] **Internet search for latest versions** — EKS 1.36, latest Terraform modules and Helm charts researched
- [x] **Pattern selected** — Pattern 2a (ArgoCD + Terraform)
- [x] **Project structure created** — `code/`, `modules/`, `configs/`, `gitops/` directories present
- [x] **Required modules generated** — eks-cluster, eks-gitops-bridge (Pattern 2a-specific)
- [ ] **Configuration customized** — Edit `configs/*.yaml` with account ID, region-specific values
- [ ] **Customization patches applied** — Proxy configuration (Kyverno injection documented)
- [x] **GitOps artifacts generated** — ArgoCD ApplicationSets in `gitops/` (Pattern 2a)

### Critical Build Rules (Non-Negotiable)

- [ ] **terraform fmt -check passes** — Run `terraform fmt -recursive` before apply
- [ ] **before_compute: true** — VPC CNI and Pod Identity agent configured with `before_compute = true`
- [x] **Two-phase NOT applicable** — Pattern 2a uses ArgoCD for addons (Critical Rule 1 applies to Pattern 1 only)
- [ ] **All versions pinned** — No module defaults, explicit versions in `versions.tf` and Helm charts
- [x] **Multus DISABLED** — Not enabled (Critical Rule 5)
- [x] **validation-checklist.md generated** — This file

### Pattern 2a Specific

- [ ] **ArgoCD bootstrapped by Terraform** — Helm provider installs ArgoCD as bootstrap step
- [ ] **Cluster ARN as destination** — ApplicationSets use cluster ARN, not `https://kubernetes.default.svc` (Critical Rule 10)
- [ ] **OCI Helm repoURL format** — No `oci://` prefix in `repoURL` field (Critical Rule 10b)
- [ ] **IRSA roles for addons** — Terraform creates IAM roles for Karpenter, LBC, ESO, Velero, Fluent Bit

### Design Requirements (From AGENTS.md)

#### Networking

- [ ] **VPC CIDR** — `10.100.0.0/16` (65,536 IPs)
- [ ] **Private subnets** — `/19` per AZ (8,192 IPs × 3 AZs)
- [ ] **VPC endpoints** — S3 (gateway), ECR API/DKR, Secrets Manager, STS, CloudWatch Logs, EC2 (interface)
- [ ] **VPC CNI Prefix Delegation** — `ENABLE_PREFIX_DELEGATION=true`, `WARM_PREFIX_TARGET=1`
- [ ] **Kubelet max-pods** — `--max-pods=110` in MNG launch template

#### Security & Compliance

- [ ] **KMS CMK for etcd** — EKS cluster encryption enabled with customer-managed key
- [ ] **KMS CMK for EBS** — Default EBS encryption with customer-managed key
- [ ] **Pod Identity enabled** — EKS cluster has Pod Identity addon enabled
- [ ] **Control plane logging** — All 5 log types enabled (API, audit, authenticator, controller-manager, scheduler)
- [ ] **CloudWatch log retention** — 30 days

#### Compute

- [ ] **MNG for platform services** — 3 nodes, `m6i.large`, On-Demand, taint `node-role.kubernetes.io/platform:NoSchedule`
- [ ] **Karpenter via ArgoCD** — NodePool config in `gitops/addons/` with 80% Spot weight
- [ ] **Karpenter consolidation** — `WhenEmptyOrUnderutilized`, 30s idle threshold
- [ ] **Karpenter expiration** — 168h (7 days)

#### GitOps Addons (Managed by ArgoCD)

- [ ] **Karpenter** — NodePools + EC2NodeClass in `gitops/addons/karpenter/`
- [ ] **AWS Load Balancer Controller** — IRSA role created by Terraform, Helm chart in ArgoCD
- [ ] **External Secrets Operator** — IRSA role created by Terraform, Helm chart in ArgoCD
- [ ] **Kyverno** — Helm chart + ClusterPolicies for PSA, resource quotas, NetworkPolicies
- [ ] **Calico** — Helm chart for NetworkPolicy enforcement
- [ ] **Velero** — IRSA role + S3 bucket created by Terraform, Helm chart in ArgoCD
- [ ] **Observability stack** — Fluent Bit, Prometheus, Grafana (Helm charts in ArgoCD)

---

## Pre-Deployment Steps

### 1. Configure Backend

Edit `configs/backend.hcl` with your S3 backend:

```hcl
bucket         = "your-terraform-state-bucket"
key            = "financial-services-eks-platform/terraform.tfstate"
region         = "ap-southeast-1"
dynamodb_table = "terraform-locks"
encrypt        = true
```

### 2. Customize Variables

Edit `configs/cluster.yaml` or create `terraform.tfvars`:

```hcl
aws_account_id = "123456789012"  # Your AWS account ID
cluster_name   = "financial-services-eks-platform"
region         = "ap-southeast-1"
vpc_cidr       = "10.100.0.0/16"
```

### 3. Initialize Terraform

```bash
cd /workshop/projects/financial-services-eks-platform/code
terraform init -backend-config=configs/backend.hcl
terraform fmt -recursive
terraform validate
```

### 4. Plan and Review

```bash
terraform plan -out=tfplan
# Review plan output, verify:
# - VPC endpoints created
# - KMS keys for etcd, EBS
# - EKS cluster with Pod Identity
# - MNG with 3 nodes
# - IRSA roles for addons
```

### 5. Apply

```bash
terraform apply tfplan
# Expected duration: ~16 minutes
```

### 6. Bootstrap ArgoCD

```bash
aws eks update-kubeconfig --name financial-services-eks-platform --region ap-southeast-1

# Apply ArgoCD ApplicationSets
kubectl apply -f gitops/bootstrap/argocd-projects.yaml
kubectl apply -f gitops/addons/applicationset.yaml
kubectl apply -f gitops/custom-addons/applicationset.yaml

# Wait for ArgoCD to sync (5-10 min)
kubectl get applications -n argocd -w
```

---

## Post-Deployment Validation

### Cluster Health

```bash
# Control plane accessible
kubectl get nodes

# Platform MNG nodes ready
kubectl get nodes -l node-role.kubernetes.io/platform=true

# ArgoCD applications synced
kubectl get applications -n argocd
```

### Addon Health

```bash
# Karpenter running
kubectl get pods -n karpenter

# AWS LBC running
kubectl get pods -n kube-system -l app.kubernetes.io/name=aws-load-balancer-controller

# ESO running
kubectl get pods -n external-secrets

# Kyverno running
kubectl get pods -n kyverno

# Calico running
kubectl get pods -n calico-system
```

### Security Validation

```bash
# Pod Identity enabled
aws eks describe-cluster --name financial-services-eks-platform --region ap-southeast-1 --query 'cluster.podIdentityConfig'

# Control plane logging enabled
aws eks describe-cluster --name financial-services-eks-platform --region ap-southeast-1 --query 'cluster.logging'

# KMS encryption enabled
aws eks describe-cluster --name financial-services-eks-platform --region ap-southeast-1 --query 'cluster.encryptionConfig'
```

---

## Known Issues & Mitigations

### Issue: Terraform Plan Slow (>2 min)

**Cause:** Using OpenTofu instead of HashiCorp Terraform (Critical Rule 11 violation)

**Fix:**
```bash
terraform version  # Must show "Terraform v1.14.5" or later, NOT "OpenTofu"
# If OpenTofu: uninstall and install HashiCorp Terraform
```

### Issue: Nodes Fail with "NetworkPluginNotReady"

**Cause:** VPC CNI addon not configured with `before_compute = true` (Critical Rule 2)

**Fix:** Verify in `main.tf`:
```hcl
vpc_cni = {
  before_compute = true
  # ...
}
```

### Issue: ArgoCD Applications Stuck in "Unknown" State

**Cause:** Destination server using `https://kubernetes.default.svc` instead of cluster ARN (Critical Rule 10)

**Fix:** Update ApplicationSets to use cluster ARN:
```yaml
destination:
  server: arn:aws:eks:ap-southeast-1:123456789012:cluster/financial-services-eks-platform
```

---

## Compliance Validation

### PCI-DSS Controls

- [ ] **Requirement 1.2.1** — NetworkPolicies enforced (Calico deployed, policies generated by Kyverno)
- [ ] **Requirement 2.2** — PSA `restricted` mode enforced (Kyverno policies validate)
- [ ] **Requirement 3.5** — KMS CMK for all encryption (etcd, EBS, Secrets Manager, logs)
- [ ] **Requirement 10.1** — Audit logging enabled (EKS control plane logs to CloudWatch)

### SOC2 Controls

- [ ] **CC6.1** — Access control (Pod Identity, RBAC configured)
- [ ] **CC6.6** — Encryption (KMS CMK validated above)
- [ ] **CC8.1** — Change management (GitOps via ArgoCD, Terraform state tracking)

### ISO 27001 Controls

- [ ] **A.9** — Access control (Pod Identity, namespace RBAC)
- [ ] **A.10** — Cryptography (KMS CMK for all data at rest)
- [ ] **A.12** — Operations security (Kyverno policies, PSA enforcement)

---

## Next Steps After Validation

1. **Onboard first tenant team** — Test automated namespace creation (Kyverno generate policies)
2. **Deploy sample workload** — Verify Pod Identity, ESO secret sync, NetworkPolicy isolation
3. **Configure Velero backup** — Schedule hourly cluster backups to S3
4. **Set up Kubecost** — Enable per-namespace cost attribution
5. **Run CIS EKS Benchmark** — `kubectl apply -f https://raw.githubusercontent.com/aquasecurity/kube-bench/main/job-eks.yaml`
6. **DR drill** — Test Velero backup/restore to secondary region (ap-southeast-2)

---

**Generated:** 2026-06-08  
**Pattern:** 2a (ArgoCD + Terraform)  
**Status:** 🚧 Scaffold complete, awaiting customization and deployment
