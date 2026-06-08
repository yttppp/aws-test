# AGENTS.md — Build Agent Instructions

## Purpose

This file provides **machine-readable** instructions for the `eks-build` skill to generate Terraform code from this design.

---

## Agent: eks-build

### Required Reading

<agent name="eks-build">
  <required-reading>
    <file path="architecture/system-architecture.md" purpose="Cluster architecture, component specs, networking, multi-tenancy model, observability stack" />
    <file path="architecture/security-architecture.md" purpose="Security controls, IAM model (Pod Identity), encryption (KMS CMK), NetworkPolicies, audit logging" />
  </required-reading>
  <optional-reading>
    <file path="architecture/architecture-decision-records/" purpose="ADRs for all technology choices — read for detailed rationale if ambiguous" />
    <file path="appendices/architecture-integration-validation.md" purpose="Service limits analysis, technical feasibility validation" />
    <file path="appendices/input-assessment-analysis.md" purpose="Original requirements from stakeholders" />
  </optional-reading>
  <design-decisions>
    <!-- Core Decisions -->
    <decision key="pattern" value="2a" />  <!-- ArgoCD + Terraform -->
    <decision key="eks-version" value="1.36" />
    <decision key="region" value="ap-southeast-1" />
    <decision key="azs" value="3" />  <!-- ap-southeast-1a, 1b, 1c -->
    
    <!-- Compute -->
    <decision key="compute" value="karpenter" />
    <decision key="mng" value="platform-services" />  <!-- Optional MNG for Karpenter, ArgoCD, observability -->
    <decision key="instance-types" value="m6i.xlarge,m6i.2xlarge,m6i.4xlarge,r6i.xlarge,r6i.2xlarge" />
    <decision key="spot-enabled" value="true" />
    <decision key="spot-ratio" value="0.8" />  <!-- 80% Spot, 20% On-Demand -->
    <decision key="graviton-future" value="true" />  <!-- Graviton node pool documented, not implemented initially -->
    
    <!-- Networking -->
    <decision key="vpc-cidr" value="10.100.0.0/16" />
    <decision key="vpc-cni-mode" value="prefix-delegation" />
    <decision key="max-pods-per-node" value="110" />
    <decision key="ingress" value="alb" />  <!-- AWS Load Balancer Controller -->
    <decision key="network-policy-engine" value="calico" />
    
    <!-- Security -->
    <decision key="iam-model" value="pod-identity" />
    <decision key="psa-tenant" value="restricted" />
    <decision key="psa-platform" value="baseline" />
    <decision key="policy-engine" value="kyverno" />
    <decision key="secrets" value="external-secrets-operator" />
    <decision key="kms-encryption" value="true" />  <!-- etcd, EBS, ECR, Secrets Manager, logs -->
    
    <!-- Multi-Tenancy -->
    <decision key="tenant-count" value="10" />  <!-- Scaling to 20+ -->
    <decision key="isolation-level" value="medium" />  <!-- ResourceQuota, PSA, Kyverno, NetworkPolicies -->
    <decision key="hard-isolation-option" value="true" />  <!-- Dedicated NodePool for Restricted data workloads -->
    <decision key="automated-onboarding" value="true" />  <!-- Kyverno generate policies -->
    
    <!-- Observability -->
    <decision key="observability" value="hybrid" />  <!-- CloudWatch + Datadog + Prometheus + OpenSearch -->
    <decision key="log-retention-cloudwatch" value="30" />  <!-- Days -->
    <decision key="log-retention-opensearch" value="90" />  <!-- Days, audit logs -->
    
    <!-- DR & Backup -->
    <decision key="dr-strategy" value="backup-restore" />  <!-- Velero hourly, RDS snapshots -->
    <decision key="backup-retention" value="30" />  <!-- Days -->
    <decision key="cross-region-replication" value="ap-southeast-2" />  <!-- Sydney -->
    
    <!-- Constraints -->
    <decision key="air-gapped" value="false" />  <!-- Private subnets, VPC endpoints, NAT Gateway -->
    <decision key="proxy" value="true" />  <!-- HTTP proxy injection via Kyverno -->
    <decision key="private-registry" value="false" />  <!-- ECR + Harbor, not fully air-gapped -->
    <decision key="compliance" value="strict" />  <!-- PCI-DSS, SOC2, ISO 27001, MAS TRM -->
  </design-decisions>
</agent>

---

## Key Implementation Notes for eks-build

### Pattern 2a: ArgoCD + Terraform

**Terraform responsibilities:**
- VPC (subnets, route tables, NAT Gateways, VPC endpoints)
- EKS cluster (control plane, KMS key for etcd encryption, logging)
- IAM roles (node role, Pod Identity roles for addons, IRSA if needed)
- Managed Node Group (platform-services, 3 nodes, m6i.large On-Demand)
- KMS keys (etcd, EBS, ECR, Secrets Manager, CloudWatch Logs, OpenSearch)
- Security Groups (ALB, worker nodes, RDS, ElastiCache, OpenSearch)
- **Initial ArgoCD bootstrap** (Terraform Helm provider installs ArgoCD, then hands off)

**ArgoCD responsibilities** (via app-of-apps pattern):
- Karpenter (NodePools, EC2NodeClass)
- AWS Load Balancer Controller (Helm chart)
- External Secrets Operator (Helm chart)
- Kyverno (Helm chart + ClusterPolicies)
- Calico (Helm chart + NetworkPolicies)
- Observability stack (Prometheus, Grafana, Datadog Agent, Fluent Bit)
- Tenant namespace templates (ApplicationSets auto-generate per team)

### VPC Endpoints (Required for Private Networking)

**Gateway endpoints:**
- S3 (Karpenter AMI pull, Velero backups)
- DynamoDB (if used for state locking)

**Interface endpoints:**
- ECR API (com.amazonaws.ap-southeast-1.ecr.api)
- ECR DKR (com.amazonaws.ap-southeast-1.ecr.dkr)
- Secrets Manager (com.amazonaws.ap-southeast-1.secretsmanager)
- STS (com.amazonaws.ap-southeast-1.sts)
- CloudWatch Logs (com.amazonaws.ap-southeast-1.logs)
- EC2 (com.amazonaws.ap-southeast-1.ec2) — Karpenter instance launches

### VPC CNI Prefix Delegation

**Configuration:**
```yaml
env:
- name: ENABLE_PREFIX_DELEGATION
  value: "true"
- name: WARM_PREFIX_TARGET
  value: "1"
- name: WARM_IP_TARGET
  value: "5"
- name: MINIMUM_IP_TARGET
  value: "10"
```

**Kubelet max-pods:** Set `--max-pods=110` in node launch template.

### Karpenter NodePools

**General Purpose (x86):**
- Instance families: m6i, m6a, r6i, r6a, c6i, c6a
- Sizes: xlarge, 2xlarge, 4xlarge
- Purchase options: On-Demand + Spot (80% Spot via weight)
- Consolidation: WhenEmptyOrUnderutilized, 30s idle threshold
- Expiration: 168h (7 days)

**Restricted Data (optional, future):**
- Instance families: m6i, r6i
- Purchase options: On-Demand only (no Spot for compliance)
- Taint: `data-classification=restricted:NoSchedule`

### Kyverno Policies (Auto-Generated on Namespace Creation)

**Generate:**
- RoleBinding (team-edit → AD group)
- ResourceQuota (prod: 50 CPU, 100Gi memory; staging: 20 CPU, 40Gi memory)
- LimitRange (default requests: 100m CPU, 128Mi memory)
- NetworkPolicy (default deny ingress, allow same namespace, allow from ingress, allow DNS)
- ExternalSecret (team-specific SecretStore → Secrets Manager path `/eks/tenants/<team>/`)

### Compliance Requirements (Critical Build Rules)

**PSA enforcement:**
- Tenant namespaces: `pod-security.kubernetes.io/enforce: restricted`
- Platform namespaces: `pod-security.kubernetes.io/enforce: baseline`

**KMS encryption:**
- EKS etcd: Customer-managed KMS key
- EBS volumes: Customer-managed KMS key (node volumes + PVCs)
- ECR: KMS encryption enabled
- Secrets Manager: Customer-managed KMS key
- CloudWatch Logs: Customer-managed KMS key

**Audit logging:**
- EKS control plane logs: API server, audit, authenticator, controller-manager, scheduler → CloudWatch (30-day retention)
- VPC Flow Logs: Enabled, CloudWatch (30-day retention)

### Cost Optimization Flags

- Karpenter Spot enabled (80% capacity)
- Karpenter consolidation enabled
- gp3 EBS volumes (default, 20% cheaper than gp2)
- VPC endpoints (reduce NAT Gateway data processing charges)
- Graviton node pool (future optimization, not implemented initially)

---

## Validation Checklist (Build Stage)

After Terraform generation:

- [ ] VPC CIDR is /16 (65,536 IPs)
- [ ] Private subnets are /19 per AZ (8,192 IPs each)
- [ ] VPC CNI Prefix Delegation enabled (`ENABLE_PREFIX_DELEGATION=true`)
- [ ] Kubelet max-pods=110 in node launch template
- [ ] KMS CMK for EKS etcd encryption
- [ ] KMS CMK for EBS volume encryption
- [ ] EKS control plane logging enabled (5 log types)
- [ ] Karpenter NodePool includes Spot instances (80% weight)
- [ ] Karpenter consolidation policy: WhenEmptyOrUnderutilized
- [ ] MNG for platform services (3 nodes, On-Demand, m6i.large)
- [ ] ArgoCD Helm release created by Terraform (bootstrap only)
- [ ] Pod Identity enabled on EKS cluster
- [ ] Security Groups created (ALB, worker nodes, RDS, ElastiCache)
- [ ] VPC endpoints created (S3, ECR, Secrets Manager, STS, CloudWatch)

---

## References

- **Design Workflow:** See `../CLAUDE.md` (APEX Workshop Tutor instructions)
- **EKS Build Skill:** See `.claude/skills/eks-build/SKILL.md`
- **Validation Results:** See `appendices/architecture-integration-validation.md` (Stage 3), `appendices/iterations/score-sheet-iteration-1.md` (Stage 4)

---

**Generated:** 2026-06-08  
**Design Agent:** APEX EKS Design Agent  
**Status:** ✅ Ready for eks-build handoff
