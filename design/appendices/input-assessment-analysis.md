# Input Assessment Analysis

## Document Metadata

| Field | Value |
|-------|-------|
| **Project** | financial-services-eks-platform |
| **Assessment Date** | 2026-06-08 |
| **Assessed By** | APEX EKS Design Agent |
| **Stage** | 1 - Input Assessment |

---

## Executive Summary

This assessment analyzes requirements for a **production-grade, multi-tenant Amazon EKS platform** supporting a digital wallet and financial services ecosystem in the Asia-Pacific region (Singapore). The platform must comply with multiple regulatory frameworks (PCI-DSS, SOC2, ISO 27001, MAS TRM) while serving ~50 microservices across 10 application teams, scaling to 20+ teams.

**Key characteristics:**
- **Scale:** 500-1000 pods at steady state, spiky traffic patterns
- **Security posture:** Private-by-default, defense-in-depth, comprehensive encryption
- **Operational model:** Platform team owns baseline, app teams own workloads
- **Tooling:** Enterprise-grade observability stack (CloudWatch, Datadog, Prometheus, OpenSearch)

---

## 1. Business Context

### 1.1 Project Scope

**Platform purpose:**  
Production EKS platform for digital wallet/financial services ecosystem supporting:
- Customer-facing web/mobile APIs
- Backend microservices (internal APIs, business logic)
- Asynchronous worker services (event processing, background jobs)
- Scheduled jobs (CronJobs for batch processing, reconciliation)
- Platform services (shared infrastructure components)

**Target workload scale:**
- ~50 microservices currently
- 500-1000 pods at steady state
- Mixed traffic patterns: steady baseline + spikes during peak windows (payday, campaigns, payment events)

### 1.2 Stakeholders & Ownership

**Platform/Cloud Team** owns:
- EKS cluster baseline (control plane, node groups, networking)
- IAM roles and policies
- Add-ons (observability, ingress, security tools)
- GitOps deployment pipelines and guardrails
- Security controls and compliance tooling
- Operational standards and SLOs

**Application Teams** (10 teams, scaling to 20+) own:
- Namespaces and workload deployments
- Helm charts / Kustomize manifests
- Application configs and secrets
- Runtime dependencies
- Application-level scaling parameters

**Clear boundary:** Platform provides the *rails*, app teams run on them.

### 1.3 Success Criteria

| Criterion | Target |
|-----------|--------|
| **Availability** | 99.9% - 99.95% for production workloads |
| **Compliance** | Pass PCI-DSS, SOC2, ISO 27001, MAS TRM audits |
| **Scalability** | Support 20+ tenant teams without architecture rework |
| **Cost efficiency** | Optimize compute via Karpenter, Spot, future Graviton adoption |
| **Security** | Zero privileged containers in tenant namespaces, all secrets encrypted |
| **Operational excellence** | Automated tenant onboarding, observability-first, in-place upgrades |

### 1.4 Timeline & Constraints

**Timeline:** Not specified — design documentation for implementation readiness

**Budget:** Not specified — focus on cost-optimized architecture (Karpenter consolidation, Spot, Graviton roadmap)

---

## 2. Technical Context

### 2.1 AWS Account Model

**Multi-account architecture** using AWS Organizations / Control Tower:
- Centralized governance via Control Tower guardrails
- Assumed pattern: Workload accounts (prod, staging, dev) + shared services account (networking, registry, monitoring)
- Cross-account IAM roles for GitLab CI pipelines
- Centralized logging account for compliance retention

**Design impact:** Must support cross-account IAM (Pod Identity / IRSA to access shared services), centralized ECR, CloudWatch log aggregation.

### 2.2 Networking & Connectivity

**VPC:**  
Greenfield design with enterprise connectivity requirements. Assumed pattern:
- Multi-AZ private subnets for EKS worker nodes
- Public subnets for NAT Gateway and external-facing ALBs
- VPC endpoints for AWS service access (minimize NAT egress costs, reduce internet dependency)
- Transit Gateway or VPC Peering for connectivity to shared services VPC and on-premises networks

**Region:**  
Primary: **ap-southeast-1 (Singapore)**  
- Multi-AZ deployment across 3 AZs for high availability
- Single-region to start; pilot light DR option documented for future

**Connectivity requirements:**
- Private worker nodes (no public IPs)
- Controlled egress via NAT Gateway or enterprise HTTP proxy
- Public ingress only via approved entry points (ALB with WAF, API Gateway)
- VPC endpoints for S3, ECR, EC2, STS, Secrets Manager, CloudWatch, etc.

### 2.3 Existing Tooling

| Tool Category | Selection | Notes |
|--------------|-----------|-------|
| **CI/CD** | GitLab CI | Enterprise pipelines, cross-account deployment, security scanning |
| **Container Registry** | ECR + Harbor | ECR for runtime, Harbor for governance (signing, scanning, replication) |
| **Secrets Management** | AWS Secrets Manager | KMS-encrypted, integrated with ESO for K8s sync |
| **Observability** | CloudWatch + Datadog + Prometheus/Grafana + OpenSearch | Hybrid: AWS-native logs, Datadog APM, Prometheus metrics, OpenSearch audit logs |
| **GitOps** | ArgoCD | Declarative deployments, app-of-apps pattern, multi-tenancy support |

**Design impact:**  
- Pattern 2a (ArgoCD + Terraform) aligns with existing GitOps investment
- Harbor integration: Build → Harbor (scan/sign) → ECR (runtime pull)
- Multi-sink observability: CloudWatch for compliance, Datadog for real-time, OpenSearch for audit

### 2.4 Service Dependencies

**Externalized stateful services** (not on EKS):
- **Relational databases:** Amazon RDS / Aurora (PostgreSQL, MySQL)
- **Caching:** Amazon ElastiCache (Redis)
- **Event streaming:** Amazon MSK (Kafka)
- **Object storage:** Amazon S3
- **Search/analytics:** Amazon OpenSearch

**Minimal persistent volumes on EKS:**
- EBS CSI driver for block storage (platform tools, observability)
- EFS CSI driver for shared filesystem workloads (if unavoidable)
- FSx for Lustre (only if specific high-performance requirements exist)

**Design impact:** Focus on stateless workload patterns, rely on AWS-managed services for durability/backups.

---

## 3. Constraints & Compliance

### 3.1 Network Security

**Private-by-default architecture:**
- Worker nodes in private subnets (no public IPs)
- No direct internet access from nodes
- VPC endpoints for AWS service access (S3, ECR, Secrets Manager, CloudWatch)
- Controlled outbound via NAT Gateway or enterprise HTTP proxy
- Public ingress restricted to approved entry points:
  - External ALB (with WAF)
  - API Gateway (if applicable)
  - Ingress controller

**Proxy requirements:**
- HTTP/HTTPS proxy support for workloads requiring outbound internet
- Proxy configuration injection via environment variables or ConfigMaps
- `NO_PROXY` list: cluster CIDR, service CIDR, VPC CIDR, AWS metadata endpoint (169.254.169.254)
- Egress logging and destination restrictions where possible

**Design impact:**
- VPC endpoint strategy documented
- Proxy configuration in node launch templates, propagated to workloads
- Recommendation: migrate to VPC-endpoint-only over time (reduce NAT costs, improve security)

### 3.2 Compliance Frameworks

Platform must align with:

| Framework | Scope | Key Controls |
|-----------|-------|--------------|
| **PCI-DSS** | Payment card data / payment-adjacent systems | Encryption at rest/in transit, access logging, network segmentation, secrets never in Git |
| **SOC2** | Security, availability, confidentiality, operational controls | Change management, incident response, access control, audit logging |
| **ISO 27001** | Information security management | Risk assessment, asset inventory, access control, cryptographic controls |
| **MAS TRM** | Monetary Authority of Singapore technology risk guidelines | Cyber resilience, third-party risk, BC/DR, security testing |
| **Data Privacy** | Philippine Data Privacy Act, regional equivalents | PII protection, consent management, data minimization, breach notification |

**Design impact:**
- Control mapping to each framework in security architecture document
- Audit logging (CloudWatch, OpenSearch) with long-term retention (30 days+)
- Encryption at rest (KMS CMK) for all data stores
- Network segmentation (NetworkPolicies, Security Groups)
- Validation checklist for compliance gaps

**Note:** This is a **reference architecture**, not a formal compliance certification. Output maps controls to compliance intent, identifies gaps, and lists validation items for audit readiness.

### 3.3 Data Classification

Four-tier model:

| Level | Definition | Examples | Controls |
|-------|------------|----------|----------|
| **Public** | Approved for public disclosure | Marketing content, public APIs | Standard encryption |
| **Internal** | Internal operational data, low sensitivity | Service logs, metrics, internal docs | Encryption, access control |
| **Confidential** | Business-sensitive data | System configs, performance data, business logic | Encryption + audit logging + RBAC |
| **Restricted** | Highly sensitive regulated data | PII, financial transactions, secrets, credentials, payment data | **Enhanced isolation** (dedicated node pools optional), mandatory encryption (KMS CMK), audit logging, least privilege access, PII scrubbing in logs |

**Design impact:**
- Workloads handling **Restricted** data: Consider hard isolation (dedicated node pools with taints/tolerations) or separate clusters
- Log scrubbing: Ensure logs never expose PII, tokens, secrets, or sensitive payloads
- Secrets never stored in Git or container images
- Pod Security Admission (PSA) `restricted` mode enforced for tenant namespaces

### 3.4 Encryption Requirements

**Beyond AWS defaults — comprehensive KMS CMK usage:**

| Component | Encryption Requirement |
|-----------|----------------------|
| **EKS etcd** | KMS CMK for Kubernetes secrets at rest |
| **EBS volumes** | Customer-managed KMS keys for node volumes and persistent volumes |
| **ECR** | KMS encryption for container images |
| **Secrets Manager** | KMS-encrypted secrets |
| **CloudWatch Logs** | KMS-encrypted log groups |
| **OpenSearch** | KMS encryption at rest |
| **S3** | KMS encryption (supporting services) |
| **RDS / Aurora** | KMS encryption for databases (externalized) |
| **Kubernetes secrets** | External Secrets Operator (ESO) to sync from Secrets Manager, envelope encryption where applicable |
| **Ingress** | TLS termination at ALB, ACM certificates |
| **Service-to-service** | Consider mTLS for high-sensitivity workloads (service mesh or app-level) |

**Key management:**
- Document key ownership, rotation policies, access policies
- Break-glass access process for key recovery
- Least privilege: Restrict KMS key usage to specific roles (node roles, Pod Identity roles)

---

## 4. Workload Profile

### 4.1 Service Inventory

**~50 microservices** across multiple categories:

| Category | Characteristics | Scaling Pattern |
|----------|----------------|----------------|
| **Customer-facing APIs** | HTTP/REST, low latency, high availability | HPA (CPU/memory), topology spread for HA |
| **Backend APIs** | Internal gRPC/HTTP, service-to-service | HPA (CPU/memory), less aggressive scaling |
| **Async workers** | Event-driven (SQS, Kafka), batch processing | KEDA (queue depth, Kafka lag, custom metrics) |
| **CronJobs** | Scheduled batch processing, reconciliation | Fixed schedule, PDBs for critical jobs |
| **Platform services** | Observability agents, security tools, ingress | DaemonSets or static deployments, pinned to platform node pool (optional MNG) |

### 4.2 Scale Characteristics

**Steady state:** 500-1000 pods in production

**Traffic patterns:**
- **Steady baseline** during regular business hours
- **Spiky traffic** during:
  - Peak usage windows (lunchtime, evening)
  - Payday periods (salary deposits, bill payments)
  - Payment events (flash sales, merchant campaigns)
  - Scheduled job windows (end-of-day reconciliation)
  - Incident recovery scenarios (catch-up processing)

**Scaling requirements:**
- **Horizontal Pod Autoscaling (HPA):** CPU/memory-based for synchronous APIs
- **Karpenter:** Node-level autoscaling, bin-packing, consolidation during off-peak
- **KEDA:** Event-driven scaling for async workers (SQS queue depth, Kafka consumer lag, custom metrics from Datadog)

**Resource management:**
- Resource requests/limits defined per workload (no unbounded pods)
- Namespace resource quotas and LimitRanges enforced
- Pod Disruption Budgets (PDBs) for critical services (min 2 replicas available)
- Topology spread constraints or pod anti-affinity for HA (spread across AZs)

### 4.3 Stateful vs Stateless

**Stateful workloads:** Externalized to AWS-managed services (RDS, ElastiCache, MSK, S3, OpenSearch)

**Persistent volumes on EKS:**  
Minimal usage, limited to:
- Platform tools requiring local storage (observability components, Harbor cache if on-cluster)
- Temporary processing workloads (file uploads, video transcoding)
- Shared file requirements (legacy apps, batch job outputs)

**Storage drivers:**
- **EBS CSI driver:** Block storage for single-pod access
- **EFS CSI driver:** Shared filesystem for multi-pod read/write (rare)
- **FSx for Lustre:** High-performance parallel filesystem (only if specific HPC/ML requirements)

**Design principle:** Avoid running critical databases inside EKS unless strong operational justification exists. Prefer managed services for durability, backups, patching, replication, and DR.

### 4.4 GPU & Specialized Compute

**Current state:** No GPU workloads in initial design

**Future considerations:**
- ML inference workloads may be added later (fraud detection, risk scoring)
- If needed: Create separate GPU-enabled node pools (g5, p4d instances) with taints/tolerations
- Isolate ML workloads in dedicated namespaces
- Use separate scaling policies, monitoring, and cost controls
- **Recommendation:** Evaluate Amazon SageMaker for model training/hosting before running GPU-heavy workloads on EKS (lower operational burden)

### 4.5 Architecture (x86 vs ARM)

**Current state:** Mixed readiness — not all workloads Graviton-compatible yet

**Approach:**
- **Primary:** x86 node groups or Karpenter node pools (broad compatibility)
- **Optional:** Graviton/ARM node pools for compatible workloads (20-30% cost savings)

**Graviton adoption checklist:**
- Validate container images are multi-architecture (amd64 + arm64)
- Validate third-party agents, sidecars, security tools support ARM (Datadog agent, Falco, etc.)
- Use node selectors, affinity, taints, and tolerations to control workload placement
- Run performance and regression testing before migrating production workloads
- Document cost savings achieved per workload migrated

**Recommendation:** Document Graviton as a **future optimization**, not a hard initial requirement. Start with x86, incrementally migrate proven-compatible workloads.

---

## 5. Requirements Summary

### 5.1 Must-Have (P0)

- [ ] Multi-AZ EKS cluster in ap-southeast-1 (Standard deployment model)
- [ ] Karpenter for dynamic node scaling (optional MNG for platform services)
- [ ] VPC CNI with Prefix Delegation (scale to 1000+ pods)
- [ ] Private subnets for worker nodes, VPC endpoints for AWS services
- [ ] ALB ingress via AWS Load Balancer Controller
- [ ] ArgoCD + Terraform addon management (Pattern 2a)
- [ ] Pod Identity for IAM (new workloads)
- [ ] Pod Security Admission: `restricted` (tenants), `baseline` (platform)
- [ ] Kyverno policy engine for admission control
- [ ] External Secrets Operator (ESO) syncing from Secrets Manager
- [ ] KMS CMK encryption: etcd, EBS, ECR, Secrets Manager, CloudWatch Logs, OpenSearch
- [ ] CloudWatch for logs, Datadog + Prometheus/Grafana for metrics, OpenSearch for audit logs
- [ ] ECR + Harbor registry model (scan, sign, replicate)
- [ ] GitLab CI pipelines for build/deploy
- [ ] Multi-tenant isolation: medium (quotas, LimitRanges, PSA, Kyverno)
- [ ] Automated tenant onboarding (Kyverno generate + ArgoCD ApplicationSets)
- [ ] Kubecost for cost attribution (namespace labels: team, cost-center)
- [ ] Backup/restore strategy: Velero (cluster state), RDS snapshots, S3 replication
- [ ] 30-day retention for production logs and backups
- [ ] HTTP proxy support for outbound traffic
- [ ] Compliance mapping: PCI-DSS, SOC2, ISO 27001, MAS TRM

### 5.2 Should-Have (P1)

- [ ] Pilot light DR option documented (warm standby in ap-southeast-2)
- [ ] KEDA for event-driven scaling (SQS, Kafka lag)
- [ ] PDBs for critical services (min 2 available)
- [ ] Topology spread constraints for HA
- [ ] NetworkPolicies for namespace isolation
- [ ] Graviton adoption roadmap (cost optimization)
- [ ] mTLS consideration for high-sensitivity workloads
- [ ] Break-glass KMS key access process
- [ ] PII scrubbing in application logs
- [ ] Security scanning in Harbor and ECR
- [ ] CIS EKS Benchmark alignment
- [ ] Upgrade runbooks and testing strategy

### 5.3 Could-Have (P2)

- [ ] Service mesh (Istio, Linkerd) for mTLS enforcement
- [ ] Gateway API (next-gen ingress)
- [ ] VPC Lattice for cross-VPC service-to-service
- [ ] EKS Managed Capabilities evaluation (ArgoCD, ACK, KRO)
- [ ] Multi-region active-active (if business demands <1hr RTO)
- [ ] GPU node pools for future ML workloads
- [ ] Separate clusters for highest-sensitivity tenants (Restricted data)
- [ ] FSx for Lustre (HPC workloads)
- [ ] Cost anomaly detection and alerting
- [ ] Chaos engineering for resilience testing

### 5.4 Explicitly Out of Scope

- EKS Auto Mode (requires full control for compliance/multi-tenancy)
- Fargate (doesn't fit scale, tooling, or node-level control requirements)
- EKS on Outposts / EKS Anywhere (not applicable)
- Running critical databases on EKS (externalized to RDS/Aurora)
- Initial GPU workloads (future consideration)
- Multi-region active-active (single region to start)

---

## 6. Identified Gaps & Assumptions

### 6.1 Gaps Requiring Clarification

| Gap | Impact | Recommendation |
|-----|--------|----------------|
| **Specific availability SLA** | Design PDB strategy, DR approach | Assume 99.9%-99.95% for now, confirm with stakeholders |
| **RTO/RPO requirements** | DR strategy (backup/restore vs pilot light) | Assume RTO <4hr, RPO <1hr for backup/restore; document pilot light for <30min RTO |
| **Specific VPC CIDR ranges** | Prefix Delegation sizing, VPC endpoint planning | Assume /16 VPC, /19 private subnets per AZ, document IP planning in network architecture |
| **On-premises connectivity** | Transit Gateway, Direct Connect requirements | Assume Transit Gateway for hybrid connectivity, document in network ADR |
| **Specific compliance audit timeline** | Prioritization of control implementation | Assume 12-month compliance readiness timeline |
| **Break-glass access procedures** | KMS key recovery, emergency cluster access | Document process in security architecture, require MFA + audit trail |
| **Cost budget / FinOps targets** | Spot usage, Graviton migration urgency | Assume cost optimization as ongoing initiative, not hard budget cap |

### 6.2 Assumptions Made

| Assumption | Rationale |
|------------|-----------|
| **EKS 1.36** as target version | Latest in standard support (14 months) as of June 2026 |
| **3 AZs** in ap-southeast-1 | Standard HA pattern for 99.9%+ availability |
| **No EKS Managed Capabilities** (ArgoCD, ACK, KRO) | Self-managed gives full control, aligns with Pattern 2a |
| **No immediate multi-region DR** | Single region baseline, pilot light documented for future |
| **No service mesh initially** | Complexity vs value trade-off; mTLS optional for high-sensitivity workloads |
| **Externalized state** (RDS, MSK, ElastiCache) | Best practice for financial services (managed backups, HA, compliance) |
| **Karpenter over MNG** for app workloads | Cost optimization, dynamic scaling, fits spiky traffic |
| **Pod Identity over IRSA** | Newer, simpler, recommended for new clusters |
| **Kyverno over Gatekeeper** | Easier to write/maintain, strong community, K8s-native |
| **Kubecost for cost attribution** | Industry standard for multi-tenant K8s chargeback |
| **Velero for cluster backups** | CNCF standard, supports multiple backends (S3) |
| **30-day log retention** | Compliance baseline (SOC2, PCI-DSS audit requirements) |

---

## 7. Next Steps (Stage 2: Architecture Generation)

Based on this input assessment, **Stage 2** will generate:

1. **System Architecture Document** (`architecture/system-architecture.md`)  
   - Executive summary and requirements recap
   - Cluster architecture overview with Mermaid diagrams (topology, VPC layout, addon architecture, data flow)
   - Component specifications (cluster, node groups, addons, networking, security, observability)
   - Integration points (CI/CD, registries, monitoring)
   - Customization requirements (proxy, VPC endpoints, compliance)

2. **Architecture Decision Records** (`architecture/architecture-decision-records/ADR-*.md`)  
   Minimum 7 ADRs covering:
   - ADR-001: EKS Deployment Model (Standard vs Auto Mode vs Fargate)
   - ADR-002: Compute Strategy (Karpenter vs MNG)
   - ADR-003: Networking Model (VPC CNI mode, ingress pattern)
   - ADR-004: Addon Management Pattern (Pattern 2a: ArgoCD + Terraform)
   - ADR-005: Security Posture (IAM, PSA, policy engine, secrets, encryption)
   - ADR-006: Observability Stack (CloudWatch, Datadog, Prometheus, OpenSearch)
   - ADR-007: Multi-Tenancy & Isolation (medium isolation, automated onboarding)
   - ADR-008: Disaster Recovery Strategy (backup/restore, pilot light option)
   - ADR-009: Upgrade Strategy (in-place with testing)

3. **Security Architecture Document** (`architecture/security-architecture.md`)  
   - Defense-in-depth layers
   - IAM model (Pod Identity, access entries, least privilege)
   - Network security (private subnets, VPC endpoints, NetworkPolicies, Security Groups)
   - Encryption at rest and in transit
   - Secrets management (ESO, Secrets Manager, KMS)
   - Pod security (PSA, Kyverno policies)
   - Audit logging and compliance mapping (PCI-DSS, SOC2, ISO 27001, MAS TRM)

4. **Mermaid Diagrams** (embedded in markdown, rendered to PNG in Stage 5)  
   - Cluster topology (control plane, node groups, AZs)
   - VPC and subnet layout (public/private, VPC endpoints, NAT Gateway)
   - Addon architecture (ArgoCD, Karpenter, observability stack, security tools)
   - Data flow (ingress → services → backends, GitOps flow)
   - Pod Identity authentication flow
   - Multi-tenancy isolation model

All design decisions will reference **latest versions** (EKS 1.36, Karpenter v1.12, ArgoCD v3.4.3, Kyverno v1.18.0, ESO v2.6.0) validated via internet search.

---

## Document Approval

| Role | Name | Status |
|------|------|--------|
| **Requirements Analyst** | APEX EKS Design Agent | ✅ Complete |
| **Design Lead** | (Stage 2) | ⏳ Pending |
| **Security Architect** | (Stage 2) | ⏳ Pending |
| **Validation Engineer** | (Stage 3-4) | ⏳ Pending |

**Next stage:** Proceed to **Stage 2: Architecture Generation**
