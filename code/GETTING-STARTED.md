# Getting Started — 5 Minute Deploy

## Prerequisites

```bash
terraform version  # Must be >= 1.14.5 (HashiCorp, NOT OpenTofu)
aws --version
kubectl version --client
```

## Deploy

```bash
# 1. Configure backend
cp configs/backend.hcl.example configs/backend.hcl
# Edit with your S3 bucket details

# 2. Init
terraform init -backend-config=configs/backend.hcl

# 3. Deploy
terraform apply -auto-approve
# Duration: ~16 minutes

# 4. Connect
aws eks update-kubeconfig --name financial-services-eks-platform --region ap-southeast-1

# 5. Verify
kubectl get nodes
# Expected: 3 nodes (platform MNG), Ready

# 6. Deploy Karpenter NodePool
kubectl apply -f gitops/addons/karpenter-nodepool.yaml

# Done! Cluster ready for workloads.
```

## What Got Deployed

- ✅ **VPC** — 10.100.0.0/16, 3 AZs, private subnets, NAT Gateways, VPC endpoints
- ✅ **EKS 1.36** — Pod Identity enabled, KMS encryption (etcd), control plane logging
- ✅ **Platform MNG** — 3× m6i.large On-Demand (hosts ArgoCD, Karpenter, observability)
- ✅ **ArgoCD** — Installed via Terraform Helm provider, ready for GitOps
- ✅ **IAM Roles** — Karpenter, LBC, ESO, Fluent Bit (Pod Identity)
- ✅ **KMS Keys** — etcd encryption, EBS encryption

## Next Steps

1. Deploy additional addons via ArgoCD (LBC, ESO, Kyverno, Calico)
2. Configure observability (Prometheus, Grafana, Fluent Bit)
3. Onboard first tenant team
4. Run security validation (CIS benchmark, PSA enforcement)

See [README.md](README.md) for full documentation.
