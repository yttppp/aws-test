# Financial Services EKS Platform

Production-grade, multi-tenant Amazon EKS infrastructure design for regulated financial services environments. Built following AWS best practices and compliance requirements for PCI-DSS, SOC2, ISO 27001, and MAS Technology Risk Management.

---

## Project Goals

This project provides a complete, production-ready reference architecture for running containerized workloads in a large-scale digital wallet / financial services ecosystem on Amazon EKS.

**Primary objectives:**
1. **Compliance-first security posture** — Defense-in-depth architecture meeting PCI-DSS, SOC2, ISO 27001, and MAS TRM requirements
2. **Multi-tenant platform** — Support 10+ engineering teams (scaling to 20+) with namespace isolation, quotas, and policy enforcement
3. **Cost-optimized compute** — 80% Spot instances via Karpenter with consolidation for 20-30% cost savings
4. **Production-grade reliability** — Multi-AZ, auto-scaling, comprehensive observability, RTO <4hr / RPO <1hr
5. **GitOps-driven operations** — ArgoCD-based continuous delivery with drift detection and self-healing
6. **Private-by-default networking** — No public IPs, VPC endpoints for all AWS services, encrypted data in transit and at rest

---

## Architecture Overview

### Deployment Model

**Pattern 2a: ArgoCD + Terraform**
- **Terraform manages**: VPC, EKS cluster, IAM roles, managed node groups, KMS keys, ArgoCD bootstrap
- **ArgoCD manages**: Kubernetes addons (Karpenter, AWS Load Balancer Controller, External Secrets Operator, Kyverno, Calico, observability stack)

This pattern provides:
- Full GitOps workflow for addon lifecycle management
- Drift detection and auto-remediation via ArgoCD self-heal
- Infrastructure-as-code for AWS resources
- Declarative addon configuration in Git

### Key Specifications

| Component | Configuration |
|-----------|---------------|
| **Region** | ap-southeast-1 (Singapore) |
| **EKS Version** | 1.36 |
| **VPC** | 10.100.0.0/16, 3 AZs, private subnets |
| **Compute** | Karpenter (80% Spot, 20% On-Demand) + Platform MNG (3x m6i.large) |
| **IAM Model** | EKS Pod Identity (simpler than IRSA) |
| **Pod Density** | VPC CNI Prefix Delegation: 110 pods/node (vs 58 default) |
| **Encryption** | KMS CMK for etcd, EBS volumes, Secrets Manager, CloudWatch Logs |
| **Multi-tenancy** | Medium isolation: ResourceQuotas, Pod Security Admission (restricted), NetworkPolicies |
| **Observability** | Hybrid: CloudWatch, Datadog, Prometheus, OpenSearch |
| **Backup/DR** | Velero hourly, RDS snapshots, RTO <4hr, RPO <1hr |

### Architecture Highlights

**Defense-in-Depth Security (6 Layers):**
1. Perimeter: Private subnets, VPC endpoints, proxy for egress
2. Network: Calico NetworkPolicies, security groups
3. IAM: Pod Identity, least-privilege roles, no wildcard conditions
4. Pod Security: PSA restricted mode for tenants, Kyverno policy enforcement
5. Data Protection: KMS CMK encryption (etcd, EBS, secrets, logs), secrets never in Git
6. Audit: Control plane logging, CloudTrail, VPC Flow Logs

**Cost Optimization:**
- Karpenter consolidation: ~20-30% savings
- 80% Spot instances: ~60-70% compute savings
- Graviton (arm64) option: 20-40% savings
- gp3 EBS: 20% storage savings
- VPC endpoints: Eliminate NAT Gateway costs for AWS API calls

**Compliance Mappings:**
- PCI-DSS: Network segmentation, encryption, logging, access controls
- SOC2: Security, availability, confidentiality controls
- ISO 27001: Information security management
- MAS TRM: Technology risk management guidelines

---

## What's Included

### 1. Design Documentation (`design/`)

Comprehensive architecture documentation generated via the APEX `eks-design` skill:

- **`architecture/system-architecture.md`** (12,000+ words)
  - Executive summary and requirements
  - Cluster topology with Mermaid diagrams
  - Component specifications (EKS, Karpenter, networking, security, observability)
  - Integration points (CI/CD, registries, monitoring)
  - Deployment phases (week-by-week roadmap)

- **`architecture/architecture-decision-records/`** (9 ADRs)
  - ADR-001: Deployment Model (EKS Standard vs Auto Mode)
  - ADR-002: Compute Strategy (Karpenter vs MNG)
  - ADR-003: Networking Model (VPC CNI Prefix Delegation)
  - ADR-004: Addon Management (Pattern 2a: ArgoCD + Terraform)
  - ADR-005: Security Posture (Pod Identity, PSA, Kyverno)
  - ADR-006: Observability Strategy (Hybrid CloudWatch + Datadog)
  - ADR-007: Multi-tenancy Model (Medium isolation)
  - ADR-008: Disaster Recovery (Velero + RDS snapshots)
  - ADR-009: Upgrade Strategy (Rolling in-place upgrades)

- **`architecture/security-architecture.md`** (10,000+ words)
  - Defense-in-depth architecture with Mermaid diagrams
  - Compliance controls mapping (PCI-DSS, SOC2, ISO 27001, MAS TRM)
  - IAM model (Pod Identity flow diagram)
  - Secrets management (External Secrets Operator architecture)
  - Network security (Calico policies, private subnets)
  - Incident response playbook

- **`appendices/`**
  - Input assessment analysis (Stage 1)
  - Architecture validation (Stage 3: 98/100 score)
  - Quality review (Stage 4: 97/100 score)

**Validation Scores:**
- Stage 3 (Integration): **98/100** (threshold: 85) — Requirements coverage, component integration, service limits, technical feasibility
- Stage 4 (Quality): **97/100** (threshold: 90) — Architecture, security, reliability, cost, implementation readiness

### 2. Terraform Code (`code/`)

Production-ready Terraform implementation of Pattern 2a:

**Root Configuration:**
- `main.tf` — VPC, EKS cluster, KMS keys, VPC endpoints, Platform MNG, ArgoCD bootstrap, IRSA roles
- `variables.tf`, `outputs.tf`, `providers.tf`, `data.tf`, `locals.tf`, `versions.tf`
- `configs/backend.hcl.example` — S3 backend configuration template

**Key Features in main.tf:**
- VPC with 3-AZ deployment, NAT Gateways (HA), VPC Flow Logs
- 7 VPC endpoints (S3, ECR API/DKR, EC2, STS, CloudWatch Logs, Secrets Manager)
- KMS CMK keys for etcd and EBS encryption (rotation enabled)
- EKS 1.36 cluster with Pod Identity, control plane logging (all 5 types)
- VPC CNI addon with Prefix Delegation (`ENABLE_PREFIX_DELEGATION=true`, `max-pods=110`)
- Platform MNG: 3× m6i.large On-Demand with platform taint
- ArgoCD Helm bootstrap (3 replicas, HA)
- IRSA/Pod Identity roles for: Karpenter, AWS Load Balancer Controller, External Secrets Operator, Fluent Bit

**GitOps Configuration:**
- `gitops/addons/karpenter-nodepool.yaml` — Karpenter NodePool: 80% Spot, 110 max-pods, consolidation enabled
- `gitops/addons/`, `gitops/custom-addons/`, `gitops/bootstrap/`, `gitops/tenants/` — ArgoCD ApplicationSet placeholders

**Documentation:**
- `README.md` — Quick start, architecture summary, deployment guide, operations, troubleshooting, cost estimation
- `GETTING-STARTED.md` — 5-minute deploy walkthrough
- `validation-checklist.md` — 13-item completion checklist with Critical Build Rules

**Cost Estimate:** ~$1,583/month baseline
- EKS control plane: $73
- Platform MNG (3 nodes): $210
- Karpenter nodes (80% Spot): $850
- Networking (NAT, VPC endpoints): $150
- Storage, logs, backups: $300

---

## Critical Build Rules

Non-negotiable lessons from production EKS deployments (sourced from APEX `eks-build` skill):

1. **before_compute: true** — MANDATORY for vpc-cni and eks-pod-identity-agent addons
2. **HashiCorp Terraform required** — NOT OpenTofu (performance regression in depends_on)
3. **Version pinning** — Never use module defaults; always search for latest stable versions
4. **Multis DISABLED** — Thick-plugin race blocks all pod creation
5. **Karpenter consolidation** — Use `WhenEmptyOrUnderutilized` NOT `WhenEmpty` for cost optimization
6. **ArgoCD destination** — Use cluster ARN, NOT `https://kubernetes.default.svc`
7. **OCI Helm format** — Omit `oci://` prefix in ArgoCD repoURL

---

## Compliance Requirements Summary

### PCI-DSS
- Network segmentation (Calico NetworkPolicies)
- Encryption at rest (KMS CMK) and in transit (TLS)
- Access controls (RBAC, Pod Identity least-privilege)
- Logging and monitoring (control plane logs, audit logs, VPC Flow Logs)
- No default credentials, secrets stored in AWS Secrets Manager (never in Git/images)

### SOC2
- Security: IAM, PSA restricted mode, network policies, KMS encryption
- Availability: Multi-AZ, PodDisruptionBudgets, health probes, Velero backups
- Confidentiality: Secrets management, encrypted storage, private networking

### ISO 27001
- Information security management system (ISMS) alignment
- Risk assessment via architecture validation scoring
- Security controls documentation in ADRs

### MAS Technology Risk Management
- Technology risk governance
- Security-by-design architecture
- Incident response procedures
- Audit trail and logging

---

## Getting Started

### Prerequisites

```bash
terraform version  # Must be >= 1.14.5 (HashiCorp, NOT OpenTofu)
aws --version      # AWS CLI v2
kubectl version    # kubectl 1.36+
helm version       # Helm 3.x
```

### Quick Deploy

```bash
cd code/

# 1. Configure backend (if using S3 remote state)
cp configs/backend.hcl.example configs/backend.hcl
# Edit with your S3 bucket details

# 2. Initialize Terraform
terraform init

# 3. Review plan
terraform plan

# 4. Deploy
terraform apply
# Duration: ~16 minutes

# 5. Connect to cluster
aws eks update-kubeconfig --name financial-services-eks-platform --region ap-southeast-1

# 6. Verify
kubectl get nodes
# Expected: 3 nodes (platform MNG), Ready

# 7. Deploy Karpenter NodePool
kubectl apply -f gitops/addons/karpenter-nodepool.yaml

# Done! Cluster ready for workloads.
```

### What Gets Deployed

- ✅ VPC (10.100.0.0/16, 3 AZs, private subnets, NAT Gateways, VPC endpoints)
- ✅ EKS 1.36 (Pod Identity, KMS encryption, control plane logging)
- ✅ Platform MNG (3× m6i.large On-Demand with platform taint)
- ✅ ArgoCD (3 replicas, installed via Terraform Helm provider)
- ✅ IAM Roles (Karpenter, LBC, ESO, Fluent Bit via Pod Identity)
- ✅ KMS Keys (etcd encryption, EBS encryption)

---

## Next Steps

After initial deployment:

1. **Deploy addons via ArgoCD**
   - AWS Load Balancer Controller
   - External Secrets Operator
   - Kyverno (policy enforcement)
   - Calico (network policies)
   - Observability stack (Prometheus, Grafana, Fluent Bit)

2. **Onboard first tenant team**
   - Create namespace with ResourceQuota
   - Apply PSA restricted mode
   - Configure Kyverno policies (auto-create RBAC, quotas, NetworkPolicies)
   - Provision IAM role via Pod Identity

3. **Security validation**
   - Run CIS Benchmark scan
   - Verify PSA enforcement
   - Test NetworkPolicy isolation
   - Audit RBAC permissions

4. **Operational readiness**
   - Configure CloudWatch alerts
   - Set up Datadog dashboards
   - Test Velero backup/restore
   - Validate incident response runbook

---

## Project Structure

```
financial-services-eks-platform/
├── README.md                          # This file
├── design/                            # Architecture documentation
│   ├── README.md                      # Navigation guide
│   ├── AGENTS.md                      # Build agent instructions
│   ├── architecture/
│   │   ├── system-architecture.md     # 12k word architecture doc
│   │   ├── security-architecture.md   # 10k word security doc
│   │   └── architecture-decision-records/
│   │       ├── ADR-001-deployment-model.md
│   │       └── ... (9 ADRs total)
│   └── appendices/
│       ├── input-assessment-analysis.md
│       ├── architecture-integration-validation.md
│       └── iterations/
│           └── score-sheet-iteration-1.md
└── code/                              # Terraform implementation
    ├── README.md                      # Deployment guide
    ├── GETTING-STARTED.md             # Quick start
    ├── validation-checklist.md        # Completion checklist
    ├── main.tf                        # Root configuration
    ├── variables.tf, outputs.tf, providers.tf, data.tf, locals.tf, versions.tf
    ├── configs/
    │   └── backend.hcl.example        # S3 backend config
    ├── modules/                       # Custom modules (placeholder)
    │   ├── eks-cluster/
    │   ├── eks-gitops-bridge/
    │   └── custom-addons/
    ├── gitops/                        # ArgoCD configurations
    │   ├── addons/
    │   │   └── karpenter-nodepool.yaml
    │   ├── custom-addons/
    │   ├── bootstrap/
    │   └── tenants/
    └── scripts/                       # Validation scripts (placeholder)
```

---

## Workshop Context

This project was created as part of the **APEX (Agentic Platform Engineering Experience) Workshop** — demonstrating AI-assisted infrastructure design and implementation for production EKS platforms.

**Workshop Journey:**
- **Day 0 (Design)** — Used APEX `eks-design` skill to generate comprehensive architecture documentation through an 8-phase structured questionnaire with validation scoring gates
- **Day 1 (Build)** — Used APEX `eks-build` skill to generate production-ready Terraform code following Pattern 2a
- **Day 2 (Operate)** — (Next step) Use APEX operational skills (eks-recon, eks-operation-review, eks-upgrade-check) for cluster assessment and hardening

**AI Skills Used:**
- `eks-design` — Architecture generation with ADRs and Mermaid diagrams
- `eks-build` — Terraform code generation with Critical Build Rules enforcement
- `eks-best-practices` — Decision frameworks and reference material

---

## References

**AWS Documentation:**
- [EKS Best Practices Guide](https://aws.github.io/aws-eks-best-practices/)
- [EKS User Guide](https://docs.aws.amazon.com/eks/latest/userguide/)
- [Karpenter Documentation](https://karpenter.sh/)
- [VPC CNI Plugin](https://github.com/aws/amazon-vpc-cni-k8s)

**APEX Skills:**
- [APEX Skills Repository](https://github.com/aws-samples/sample-apex-skills)
- [APEX Documentation](https://aws-samples.github.io/sample-apex-skills/)

**Terraform Modules:**
- [terraform-aws-modules/eks](https://registry.terraform.io/modules/terraform-aws-modules/eks/aws/)
- [terraform-aws-modules/vpc](https://registry.terraform.io/modules/terraform-aws-modules/vpc/aws/)
- [terraform-aws-modules/karpenter](https://registry.terraform.io/modules/terraform-aws-modules/eks/aws/latest/submodules/karpenter)

---

## License

This project is provided as-is for reference and educational purposes. Adapt to your organization's requirements and compliance standards.

---

## Contributing

This is a workshop reference project. For questions or improvements to APEX skills, see the [sample-apex-skills repository](https://github.com/aws-samples/sample-apex-skills).
