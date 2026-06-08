# ADR-001: EKS Deployment Model

| Status | Accepted |
|--------|----------|
| **Date** | 2026-06-08 |
| **Deciders** | Platform Architecture Team |
| **Technical Story** | Select EKS deployment model for financial services platform |

---

## Context

Amazon EKS offers multiple deployment models, each with different operational overhead, control levels, and suitability for regulated environments. We must choose the model that balances operational efficiency with compliance requirements for a multi-tenant financial services platform handling 500-1000 pods across 10+ application teams.

**Deployment options:**
1. **EKS Standard:** Full control over compute, networking, addons, security posture
2. **EKS Auto Mode:** AWS-managed compute (no node management), simplified operations
3. **EKS with Fargate:** Serverless pods (no nodes), per-pod billing
4. **EKS on Outposts:** On-premises deployment for data residency
5. **EKS Anywhere:** Self-managed Kubernetes on custom hardware (air-gapped)

---

## Decision

**We will use EKS Standard** (full control, self-managed compute with Karpenter).

---

## Alternatives Considered

### Option 1: EKS Standard (CHOSEN)

**Pros:**
- ✅ Full control over compute strategy (Karpenter, MNG, instance types, Spot)
- ✅ Complete control over networking (VPC CNI modes, security groups, NetworkPolicies)
- ✅ Flexibility to implement multi-tenancy isolation (node pools, taints, SecurityGroupPolicies)
- ✅ Required for compliance audits (PCI-DSS, SOC2) — auditors can inspect all infrastructure layers
- ✅ Cost optimization via Karpenter consolidation + Spot (20-30% savings vs fully managed)
- ✅ Supports all addon management patterns (Pattern 2a: ArgoCD + Terraform)
- ✅ SSH access to nodes (troubleshooting, break-glass scenarios)
- ✅ Custom AMI support (if needed for hardening, CIS benchmarks)

**Cons:**
- ❌ Higher operational overhead (manage nodes, AMI updates, Karpenter configuration)
- ❌ Team must have Kubernetes + AWS infrastructure expertise

**Fit for requirements:**
- **Compliance:** ✅ Full infrastructure visibility for auditors
- **Multi-tenancy:** ✅ Flexible isolation (medium → hard via node pools)
- **Cost:** ✅ Karpenter + Spot optimization
- **Scale:** ✅ Supports 1000+ pods with Prefix Delegation
- **Tooling integration:** ✅ Works with GitLab CI, ArgoCD, Harbor, Datadog

---

### Option 2: EKS Auto Mode

**Pros:**
- ✅ Zero node management (AWS handles compute scaling, patching, security)
- ✅ Faster onboarding (no Karpenter configuration)
- ✅ Lower operational overhead

**Cons:**
- ❌ **Limited control over compute** (cannot choose specific instance types, Spot strategies)
- ❌ **No SSH access to nodes** (break-glass scenarios difficult)
- ❌ **No custom AMIs** (cannot apply CIS hardening, custom security tooling)
- ❌ **Compliance risk:** Auditors may require visibility into underlying infrastructure (Auto Mode abstracts this)
- ❌ **Multi-tenancy limitations:** Cannot create dedicated node pools for Restricted data workloads
- ❌ **Cost optimization uncertainty:** No Karpenter consolidation, unclear Spot utilization strategy
- ❌ **Addon compatibility:** ArgoCD + Terraform (Pattern 2a) may have limitations if AWS changes Auto Mode behavior

**Fit for requirements:**
- **Compliance:** ⚠️ Risk — limited infrastructure visibility
- **Multi-tenancy:** ❌ Cannot do hard isolation (dedicated node pools)
- **Cost:** ⚠️ Uncertain — no Karpenter consolidation
- **Scale:** ✅ AWS-managed scaling works
- **Tooling integration:** ⚠️ Partial — may conflict with self-managed addons

**Verdict:** Too opinionated for financial services compliance requirements. We need full infrastructure control for PCI-DSS, SOC2, ISO 27001 audits.

---

### Option 3: EKS with Fargate

**Pros:**
- ✅ Serverless (no nodes to manage)
- ✅ Strong pod-level isolation (each pod gets its own micro-VM)
- ✅ No Spot vs On-Demand decisions (AWS-managed)

**Cons:**
- ❌ **Cannot run DaemonSets** (Datadog Agent, Fluent Bit, Node Exporter require nodes)
- ❌ **Slower cold starts** (5-10s vs Karpenter <60s)
- ❌ **Higher cost** (per-pod billing with no consolidation optimization)
- ❌ **No local storage** (EBS CSI driver not supported, only EFS)
- ❌ **Limited observability tooling** (no node-level metrics)
- ❌ **Scale limitations:** 500-1000 pods = expensive at Fargate rates
- ❌ **No Karpenter** (Fargate is AWS-managed, no node-level autoscaling)

**Fit for requirements:**
- **Compliance:** ⚠️ Strong isolation but limited observability
- **Multi-tenancy:** ✅ Pod-level isolation is strongest
- **Cost:** ❌ Expensive at 500-1000 pod scale
- **Scale:** ❌ Not cost-effective
- **Tooling integration:** ❌ Cannot run DaemonSets (Datadog, Fluent Bit)

**Verdict:** Not suitable for steady-state 500-1000 pod workloads with DaemonSet-based observability.

---

### Option 4: EKS on Outposts

**Pros:**
- ✅ On-premises deployment (data residency for regulated jurisdictions)
- ✅ Low latency to on-prem systems

**Cons:**
- ❌ **Not applicable:** We are cloud-first (ap-southeast-1 Singapore)
- ❌ Extremely high operational overhead (manage physical hardware + EKS)
- ❌ Expensive (Outposts hardware costs)

**Verdict:** Out of scope — not needed for cloud-based deployment in Singapore.

---

### Option 5: EKS Anywhere

**Pros:**
- ✅ Self-managed Kubernetes on custom hardware (air-gapped environments)

**Cons:**
- ❌ **Not applicable:** We are using AWS cloud, not air-gapped
- ❌ Highest operational overhead (no AWS-managed control plane)
- ❌ Lose AWS integrations (IAM, VPC, EBS, etc.)

**Verdict:** Out of scope — not an air-gapped deployment.

---

## Rationale

**Why EKS Standard wins:**

1. **Compliance-first:** Financial services regulators (PCI-DSS, SOC2, ISO 27001, MAS TRM) require **full infrastructure visibility**. Auditors need to verify:
   - Node hardening (CIS benchmarks, security tooling)
   - Network segmentation (Security Groups, NetworkPolicies)
   - Encryption at rest (EBS, etcd)
   - Access control (SSH logs, IAM policies)
   
   **EKS Auto Mode abstracts infrastructure** → harder to demonstrate compliance controls.

2. **Multi-tenancy flexibility:** We need **medium isolation** (quotas, PSA, Kyverno) with the **option for hard isolation** (dedicated node pools for Restricted data workloads). Auto Mode and Fargate do not support dedicated node pools with taints/tolerations.

3. **Cost optimization:** Karpenter consolidation + Spot instances = **20-30% savings** vs fully managed options. At 500-1000 pods, this is tens of thousands of dollars annually. Auto Mode's cost optimization strategy is opaque; Fargate is expensive at scale.

4. **Operational maturity:** Our platform team has **Kubernetes + AWS expertise**. We gain more value from fine-tuning Karpenter, NetworkPolicies, and security postures than from offloading to Auto Mode.

5. **Tooling compatibility:** ArgoCD + Terraform (Pattern 2a) is battle-tested with EKS Standard. Auto Mode's compatibility with self-managed addons is less proven (risk of AWS-managed behavior changes).

6. **Break-glass access:** SSH to nodes is critical for **incident response** (debugging stuck pods, inspecting node-level issues). Auto Mode and Fargate block this.

---

## Consequences

### Positive

- ✅ Full compliance audit readiness (PCI-DSS, SOC2, ISO 27001)
- ✅ Cost optimization via Karpenter + Spot
- ✅ Flexibility for multi-tenancy isolation (hard isolation option)
- ✅ DaemonSet support (Datadog, Fluent Bit, security agents)
- ✅ Break-glass access (SSH to nodes)
- ✅ Custom AMI support (CIS hardening, future security tooling)

### Negative

- ❌ Higher operational overhead (manage Karpenter, node lifecycle, AMI updates)
- ❌ Team must maintain Kubernetes + AWS infrastructure expertise
- ❌ More moving parts (Karpenter, MNG, node groups) vs Auto Mode's simplicity

### Mitigations

- **Operational overhead:** Automate with Terraform + ArgoCD (Pattern 2a), use Karpenter drift for automatic node refresh
- **Expertise:** Invest in training, document runbooks, use EKS-provided AMIs (AL2023) with automatic patching
- **Complexity:** Start with simple Karpenter NodePools (2-3 instance types), expand only if needed

---

## Research Sources

- [EKS Deployment Options](https://docs.aws.amazon.com/eks/latest/userguide/eks-deployment-options.html)
- [EKS Auto Mode](https://docs.aws.amazon.com/eks/latest/userguide/automode.html) (launched Dec 2024)
- [EKS Best Practices: Cluster Deployment](https://aws.github.io/aws-eks-best-practices/cluster-deployment/)
- [PCI-DSS v4.0 Infrastructure Requirements](https://www.pcisecuritystandards.org/)
- [CIS EKS Benchmark 1.4.0](https://www.cisecurity.org/benchmark/kubernetes)

---

## Related ADRs

- ADR-002: Compute Strategy (Karpenter vs MNG)
- ADR-005: Security Posture (compliance controls enabled by Standard EKS)
- ADR-007: Multi-Tenancy & Isolation (node pool flexibility)

---

**Status:** ✅ Accepted  
**Last Updated:** 2026-06-08
