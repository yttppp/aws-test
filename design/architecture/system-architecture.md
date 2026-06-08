# System Architecture: Financial Services EKS Platform

## Document Metadata

| Field | Value |
|-------|-------|
| **Project** | financial-services-eks-platform |
| **Version** | 1.0 |
| **Last Updated** | 2026-06-08 |
| **Status** | Design - Stage 2 |
| **Authors** | APEX EKS Design Agent |
| **Reviewers** | Pending validation (Stage 3-4) |

---

## Executive Summary

This document defines the architecture for a **production-grade, multi-tenant Amazon EKS platform** serving a digital wallet and financial services ecosystem. The platform supports ~50 microservices across 10 application teams (scaling to 20+), handling 500-1000 pods at steady state with spiky traffic patterns during peak business events.

**Key architectural principles:**
- **Security-first:** Private-by-default networking, comprehensive encryption (KMS CMK), defense-in-depth
- **Compliance-ready:** Aligned with PCI-DSS, SOC2, ISO 27001, MAS TRM frameworks
- **Cost-optimized:** Karpenter consolidation, Spot instances, Graviton roadmap
- **Operationally mature:** GitOps (ArgoCD), automated tenant onboarding, hybrid observability
- **Scalable:** Designed for 20+ tenant teams, VPC CNI Prefix Delegation for 1000+ pods

**Target Kubernetes version:** EKS 1.36 (latest in standard support, 14-month lifecycle)

---

## 1. Requirements Recap

### 1.1 Business Requirements

| Requirement | Target |
|-------------|--------|
| **Availability** | 99.9% - 99.95% for production workloads |
| **Scale** | ~50 microservices, 500-1000 pods steady state, support 20+ teams |
| **Compliance** | PCI-DSS, SOC2, ISO 27001, MAS TRM, regional data privacy laws |
| **Cost efficiency** | Dynamic scaling (Karpenter), Spot utilization, future Graviton adoption |
| **Tenant isolation** | Medium isolation (quotas, PSA, Kyverno), hard isolation for Restricted data |
| **Operational model** | Platform team owns baseline, app teams own workloads |

### 1.2 Technical Requirements

**Environment:**
- **Region:** ap-southeast-1 (Singapore), multi-AZ (3 AZs)
- **Account model:** Multi-account (AWS Organizations / Control Tower)
- **VPC:** Greenfield, private subnets, VPC endpoints, enterprise connectivity

**Workload characteristics:**
- Customer-facing APIs (HTTP/REST)
- Backend microservices (internal gRPC/HTTP)
- Async workers (event-driven, queue-based)
- CronJobs (scheduled batch processing)
- Platform services (observability, security tools)

**Traffic patterns:**
- Steady baseline + spikes during peak events (payday, campaigns, payment processing)
- HPA for sync APIs, KEDA for async workers, Karpenter for nodes

**Security:**
- Private worker nodes (no public IPs)
- VPC endpoints for AWS services
- HTTP proxy support for outbound traffic
- KMS CMK encryption (etcd, EBS, ECR, Secrets Manager, logs)
- Pod Identity for IAM, PSA `restricted` for tenants, Kyverno policies

**Observability:**
- CloudWatch (logs, compliance retention)
- Datadog (real-time APM, metrics, traces)
- Prometheus + Grafana (cluster/infra metrics)
- OpenSearch (audit logs, SIEM integration)

**GitOps & Registry:**
- ArgoCD for declarative deployments
- GitLab CI for build pipelines
- ECR + Harbor (governance: scan, sign, replicate)

---

## 2. Cluster Architecture Overview

### 2.1 High-Level Topology

```mermaid
graph TB
    subgraph "AWS Cloud - ap-southeast-1"
        subgraph "Public Subnets (3 AZs)"
            ALB[Application Load Balancer<br/>+ AWS WAF]
            NAT1[NAT Gateway AZ-1]
            NAT2[NAT Gateway AZ-2]
            NAT3[NAT Gateway AZ-3]
        end
        
        subgraph "Private Subnets (3 AZs)"
            subgraph "EKS Control Plane (AWS-Managed)"
                CP[EKS API Server<br/>Multi-AZ HA]
            end
            
            subgraph "Worker Nodes AZ-1"
                WN1A[Karpenter Node Pool<br/>x86 / Graviton]
                WN1B[Optional MNG<br/>Platform Services]
            end
            
            subgraph "Worker Nodes AZ-2"
                WN2A[Karpenter Node Pool<br/>x86 / Graviton]
                WN2B[Optional MNG<br/>Platform Services]
            end
            
            subgraph "Worker Nodes AZ-3"
                WN3A[Karpenter Node Pool<br/>x86 / Graviton]
                WN3B[Optional MNG<br/>Platform Services]
            end
        end
        
        subgraph "VPC Endpoints"
            VPE[S3, ECR, Secrets Manager<br/>CloudWatch, STS, EC2]
        end
        
        subgraph "AWS Services"
            ECR[Amazon ECR<br/>KMS Encrypted]
            SM[Secrets Manager<br/>KMS Encrypted]
            CW[CloudWatch Logs<br/>KMS Encrypted]
            RDS[RDS / Aurora<br/>Multi-AZ]
            CACHE[ElastiCache<br/>Redis]
            MSK[Amazon MSK<br/>Kafka]
            OS[OpenSearch<br/>Audit Logs]
        end
    end
    
    subgraph "External"
        USERS[Users<br/>Web/Mobile]
        GITLAB[GitLab CI]
        HARBOR[Harbor Registry<br/>Scan + Sign]
        DATADOG[Datadog SaaS]
    end
    
    USERS -->|HTTPS| ALB
    ALB --> WN1A
    ALB --> WN2A
    ALB --> WN3A
    
    WN1A --> VPE
    WN2A --> VPE
    WN3A --> VPE
    WN1B --> VPE
    WN2B --> VPE
    WN3B --> VPE
    
    WN1A -->|Egress| NAT1
    WN2A -->|Egress| NAT2
    WN3A -->|Egress| NAT3
    
    VPE --> ECR
    VPE --> SM
    VPE --> CW
    
    WN1A --> RDS
    WN1A --> CACHE
    WN1A --> MSK
    
    GITLAB -->|Deploy| CP
    HARBOR -->|Replicate| ECR
    
    WN1A -->|Metrics/Traces| DATADOG
    WN1A -->|Logs| CW
    WN1A -->|Audit| OS
    
    CP -.->|Managed| WN1A
    CP -.->|Managed| WN2A
    CP -.->|Managed| WN3A
    CP -.->|Managed| WN1B
    CP -.->|Managed| WN2B
    CP -.->|Managed| WN3B

    style CP fill:#FF9900
    style ALB fill:#FF9900
    style ECR fill:#FF9900
    style SM fill:#FF9900
    style CW fill:#FF9900
    style RDS fill:#FF9900
    style CACHE fill:#FF9900
    style MSK fill:#FF9900
    style OS fill:#FF9900
```

### 2.2 Network Architecture

**VPC Design:**
- **CIDR:** /16 (example: 10.100.0.0/16) — 65,536 IPs
- **Public subnets:** 3x /24 per AZ (256 IPs each) — ALB, NAT Gateway
- **Private subnets:** 3x /19 per AZ (8,192 IPs each) — EKS worker nodes
  - With Prefix Delegation: ~110 pods/node on m5.xlarge → ~73 nodes per AZ → ~219 nodes total (well within /19 capacity)

**Connectivity:**
- **VPC endpoints:** S3, ECR (api + dkr), Secrets Manager, STS, EC2, CloudWatch Logs, CloudWatch Monitoring
  - Eliminates NAT costs for AWS service access
  - Improves security (no internet path)
- **NAT Gateway:** 3x (one per AZ) for workload outbound internet (package updates, external APIs)
  - Future: Migrate to VPC-endpoint-only where possible
- **Transit Gateway:** Connectivity to shared services VPC, on-premises networks (assumed)

**Security Groups:**
- **Control plane SG:** Managed by EKS, allows 443 from worker nodes
- **Worker node SG:** Allows all traffic within SG (node-to-node, pod-to-pod), 443 to control plane
- **ALB SG:** Allows 443 from internet (0.0.0.0/0), egress to worker node SG on NodePort range (30000-32767)
- **RDS SG:** Allows 5432/3306 from worker node SG only
- **ElastiCache SG:** Allows 6379 from worker node SG only
- **MSK SG:** Allows 9092/9094 from worker node SG only

```mermaid
graph LR
    subgraph "VPC: 10.100.0.0/16"
        subgraph "Public Subnets"
            PUB1[10.100.0.0/24<br/>AZ-1a]
            PUB2[10.100.1.0/24<br/>AZ-1b]
            PUB3[10.100.2.0/24<br/>AZ-1c]
        end
        
        subgraph "Private Subnets - EKS"
            PRIV1[10.100.32.0/19<br/>AZ-1a<br/>8,192 IPs]
            PRIV2[10.100.64.0/19<br/>AZ-1b<br/>8,192 IPs]
            PRIV3[10.100.96.0/19<br/>AZ-1c<br/>8,192 IPs]
        end
        
        IGW[Internet Gateway]
        
        NAT1[NAT GW<br/>AZ-1a]
        NAT2[NAT GW<br/>AZ-1b]
        NAT3[NAT GW<br/>AZ-1c]
        
        VPE1[VPC Endpoints<br/>S3, ECR, Secrets, STS, CW]
        
        TGW[Transit Gateway<br/>to Shared Services VPC]
    end
    
    IGW --> PUB1
    IGW --> PUB2
    IGW --> PUB3
    
    PUB1 --> NAT1
    PUB2 --> NAT2
    PUB3 --> NAT3
    
    PRIV1 -->|Default Route| NAT1
    PRIV2 -->|Default Route| NAT2
    PRIV3 -->|Default Route| NAT3
    
    PRIV1 --> VPE1
    PRIV2 --> VPE1
    PRIV3 --> VPE1
    
    PRIV1 --> TGW
    PRIV2 --> TGW
    PRIV3 --> TGW
    
    style PUB1 fill:#FFE0B2
    style PUB2 fill:#FFE0B2
    style PUB3 fill:#FFE0B2
    style PRIV1 fill:#C8E6C9
    style PRIV2 fill:#C8E6C9
    style PRIV3 fill:#C8E6C9
```

### 2.3 Addon Architecture

**GitOps Flow (ArgoCD + Terraform Pattern 2a):**

```mermaid
graph TB
    subgraph "Git Repository"
        TF[Terraform Configs<br/>AWS Resources]
        K8S[K8s Manifests<br/>Helm Charts]
    end
    
    subgraph "GitLab CI Pipeline"
        BUILD[Build & Test]
        SCAN[Harbor Scan<br/>+ Sign]
        PLAN[Terraform Plan]
    end
    
    subgraph "ArgoCD (On-Cluster)"
        APPS[Application CRDs]
        APPSETS[ApplicationSets<br/>Multi-Tenant]
    end
    
    subgraph "EKS Control Plane"
        API[Kubernetes API]
    end
    
    subgraph "AWS Resources"
        VPC2[VPC, Subnets]
        EKS2[EKS Cluster]
        IAM2[IAM Roles]
        KMS2[KMS Keys]
    end
    
    subgraph "K8s Add-ons"
        KARP[Karpenter]
        LBC[AWS Load Balancer Controller]
        ESO2[External Secrets Operator]
        KYVE[Kyverno]
        PROM[Prometheus]
        DD[Datadog Agent]
        FB[Fluent Bit]
    end
    
    TF --> BUILD
    K8S --> BUILD
    BUILD --> SCAN
    SCAN --> PLAN
    PLAN -->|terraform apply| VPC2
    PLAN --> EKS2
    PLAN --> IAM2
    PLAN --> KMS2
    
    K8S --> APPS
    APPS -->|GitOps Sync| API
    APPSETS -->|GitOps Sync| API
    
    API --> KARP
    API --> LBC
    API --> ESO2
    API --> KYVE
    API --> PROM
    API --> DD
    API --> FB
    
    style TF fill:#E1F5FE
    style K8S fill:#E1F5FE
    style APPS fill:#C5CAE9
    style APPSETS fill:#C5CAE9
```

---

## 3. Component Specifications

### 3.1 EKS Control Plane

| Specification | Value |
|---------------|-------|
| **Kubernetes Version** | 1.36 (latest in standard support, June 2026) |
| **Deployment Model** | EKS Standard (full control, required for compliance) |
| **Control Plane Logging** | API server, audit, authenticator, controller manager, scheduler → CloudWatch (30-day retention, KMS-encrypted) |
| **Secrets Encryption** | KMS CMK (customer-managed key) for Kubernetes secrets in etcd |
| **API Access** | Private endpoint (worker nodes) + public endpoint (restricted CIDR for GitLab CI, bastion) |
| **Authentication** | IAM (access entries via API mode, no aws-auth ConfigMap) |
| **OIDC Provider** | Enabled for Pod Identity and IRSA (if needed for legacy workloads) |

**Upgrade Strategy:** In-place upgrades with rigorous testing:
1. Test in dev environment (EKS 1.36 → 1.37 when available)
2. Validate in staging (smoke tests, integration tests, PDB validation)
3. Schedule production maintenance window (Sunday 02:00-06:00 SGT)
4. Upgrade control plane (EKS-managed, ~15 min)
5. Refresh worker nodes via Karpenter drift (or MNG rolling update)
6. Post-upgrade validation (API server health, addon compatibility, workload health)

**See:** ADR-009 (Upgrade Strategy) for detailed runbook.

### 3.2 Compute Strategy

**Primary: Karpenter v1.12** (dynamic, cost-optimized)

| Feature | Configuration |
|---------|--------------|
| **NodePools** | 2 pools: `general-purpose` (x86), `graviton-optimized` (ARM, future) |
| **Instance Types** | `general-purpose`: m6i.xlarge, m6i.2xlarge, m6i.4xlarge, r6i.xlarge, r6i.2xlarge (burstable + memory-optimized mix) |
| **Purchase Options** | On-Demand (baseline), Spot (80% of capacity, `price-capacity-optimized` strategy) |
| **Consolidation** | Enabled, 30-second idle threshold (bin-pack during scale-down) |
| **Expiration** | 168h (7 days) — force node refresh for patching |
| **Taints** | None (general-purpose), `workload=graviton:NoSchedule` (graviton-optimized) |
| **Labels** | `node.kubernetes.io/instance-type`, `karpenter.sh/capacity-type`, `eks.amazonaws.com/compute-type=karpenter` |
| **User Data** | HTTP proxy env vars, VPC CNI prefix delegation config, kubelet config (max-pods=110) |

**Optional: Managed Node Group (MNG)** (platform services)

| Feature | Configuration |
|---------|--------------|
| **Purpose** | Platform-critical services (ArgoCD, observability, Karpenter itself) |
| **Instance Type** | m6i.large (consistent, predictable) |
| **Capacity** | 3 nodes (one per AZ), On-Demand only |
| **Scaling** | Static (no ASG scaling) |
| **Taints** | `node-role.kubernetes.io/platform:NoSchedule` (only platform pods tolerate) |
| **Update Strategy** | Rolling update, max unavailable: 1 (during EKS upgrades) |

**Why Karpenter over MNG for app workloads:**
- **Cost:** 20-30% savings via Spot + consolidation
- **Flexibility:** Right-sizes nodes to pod requests (no wasted capacity)
- **Speed:** Provisions nodes in <60 seconds (vs ASG ~3-5 min)
- **Maintenance:** Automatic drift for node expiration (no manual AMI updates)

**See:** ADR-002 (Compute Strategy)

### 3.3 Networking

**VPC CNI v1.18+ with Prefix Delegation**

| Feature | Configuration |
|---------|--------------|
| **CNI Mode** | Prefix Delegation (10x more IPs per node) |
| **Max Pods/Node** | 110 (m5.xlarge: default 58 → 110 with prefix delegation) |
| **IPAM** | AWS VPC CNI (secondary IPs from VPC subnets) |
| **Security Groups for Pods** | Not enabled initially (adds complexity, evaluate for high-security workloads) |
| **Network Policies** | Calico (via EKS addon or self-managed) — enforce namespace isolation |
| **IAM** | VPC CNI Pod Identity role (remove permissions from node IAM role) |
| **Prefix Delegation Config** | `ENABLE_PREFIX_DELEGATION=true`, `WARM_PREFIX_TARGET=1` (minimize IP waste) |

**Ingress: AWS Load Balancer Controller (LBC) v2.9+**

| Feature | Configuration |
|---------|--------------|
| **Type** | Application Load Balancer (ALB) for HTTP/HTTPS |
| **Scheme** | Internet-facing (external traffic) + internal (service-to-service if needed) |
| **WAF** | AWS WAF v2 attached to ALB (OWASP Top 10, rate limiting, geo-blocking) |
| **TLS** | ACM certificates (auto-renewal), TLS 1.2+ only, strong cipher suites |
| **Target Type** | IP mode (pods directly, bypass NodePort overhead) |
| **Annotations** | `alb.ingress.kubernetes.io/target-type: ip`, `alb.ingress.kubernetes.io/scheme: internet-facing`, `alb.ingress.kubernetes.io/wafv2-acl-arn: <WAF ARN>` |
| **IAM** | LBC Pod Identity role (create/delete ALBs, target groups, WAF associations) |

**Service Mesh (Future Consideration):**
- **Not included initially** (adds operational complexity)
- **Evaluate if:** mTLS enforcement required for all service-to-service traffic (Restricted data workloads)
- **Options:** Istio (feature-rich, steep learning curve), Linkerd (simpler, mTLS focus)

**See:** ADR-003 (Networking Model)

### 3.4 Security Posture

**IAM: Pod Identity (EKS-native)**

| Feature | Configuration |
|---------|--------------|
| **IAM for Pods** | Pod Identity (simpler than IRSA, no OIDC token volume mounts) |
| **Access Entries** | API mode (no aws-auth ConfigMap) — manage via Terraform |
| **Node IAM Role** | Minimal permissions (EC2, ECR pull, CloudWatch logs, SSM for Session Manager) — no application permissions |
| **Pod IAM Roles** | Per-service roles (least privilege), attached via `serviceAccountName` + Pod Identity association |
| **Cross-Account** | Pod Identity supports cross-account access (shared services, centralized logging) |
| **Fallback** | IRSA available for legacy workloads or Fargate (if added later) |

**Pod Security Admission (PSA)**

| Namespace Type | PSA Mode | Enforcement Level |
|----------------|----------|------------------|
| **Tenant namespaces** | `enforce` | `restricted` (no privileged, no host access, seccomp `RuntimeDefault`, drop all capabilities) |
| **Platform namespaces** | `enforce` | `baseline` (observability agents, Karpenter, LBC may need elevated permissions) |
| **kube-system** | `enforce` | `privileged` (EKS-managed addons) |

**Policy Engine: Kyverno v1.18.0**

| Policy Category | Examples |
|----------------|----------|
| **Validation** | Require resource requests/limits, block `latest` image tag, enforce label schema (`app.kubernetes.io/*`, `team`, `cost-center`) |
| **Mutation** | Inject proxy env vars (`HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY`), add default NetworkPolicy if missing |
| **Generation** | Auto-create RBAC, ResourceQuota, LimitRange, NetworkPolicy when namespace created (tenant onboarding) |
| **Image Verification** | (Optional) Require signed images from Harbor (cosign signatures) |

**Secrets Management: External Secrets Operator (ESO) v2.6.0**

| Feature | Configuration |
|---------|--------------|
| **Source** | AWS Secrets Manager (KMS-encrypted) |
| **Sync** | ESO `SecretStore` per namespace, syncs to K8s `Secret` objects |
| **IAM** | ESO Pod Identity role (read secrets for all tenant namespaces, scoped by secret path prefix) |
| **Rotation** | Secrets Manager rotation triggers ESO refresh (eventual consistency, ~1 min) |
| **GitOps** | `ExternalSecret` manifests in Git, no plaintext secrets ever committed |

**Encryption at Rest**

| Component | Encryption |
|-----------|-----------|
| **EKS etcd** | KMS CMK (Kubernetes secrets) |
| **EBS volumes** | KMS CMK (node volumes, persistent volumes) |
| **ECR** | KMS encryption |
| **Secrets Manager** | KMS CMK |
| **CloudWatch Logs** | KMS CMK |
| **OpenSearch** | KMS encryption at rest |
| **S3** | KMS encryption (Velero backups) |
| **RDS / Aurora** | KMS encryption (externalized databases) |

**Encryption in Transit**

| Layer | Mechanism |
|-------|-----------|
| **Ingress** | TLS 1.2+ at ALB (ACM certificates) |
| **Control plane API** | TLS (EKS-managed) |
| **Pod-to-pod** | Kubernetes network (encrypted via VPC CNI — no additional encryption by default, mTLS optional via service mesh) |
| **Pod-to-AWS services** | HTTPS (VPC endpoints support TLS) |
| **Node-to-control plane** | TLS (EKS-managed) |

**See:** ADR-005 (Security Posture), `security-architecture.md` for defense-in-depth layers and compliance mapping.

### 3.5 Observability Stack

**Logs: CloudWatch + Fluent Bit**

| Component | Destination | Retention | Encryption |
|-----------|-------------|-----------|-----------|
| **EKS control plane logs** | CloudWatch `/aws/eks/financial-services-eks-platform/cluster` | 30 days | KMS CMK |
| **Application logs** | CloudWatch `/aws/eks/financial-services-eks-platform/application` | 30 days | KMS CMK |
| **Audit logs** | OpenSearch (via Fluent Bit) | 90 days | KMS encryption |
| **VPC Flow Logs** | CloudWatch `/aws/vpc/flow-logs` | 30 days | KMS CMK |

**Metrics: Datadog + Prometheus**

| Tool | Scope | Use Case |
|------|-------|----------|
| **Datadog** | Real-time APM, metrics, traces, dashboards | Application performance, alerting, incident response |
| **Prometheus** | Cluster/infra metrics (node, pod, K8s API) | Capacity planning, Karpenter autoscaling signals, Grafana dashboards |
| **CloudWatch Container Insights** | EKS cluster metrics (basic) | Cost-effective baseline, integration with CloudWatch Alarms |

**Tracing: Datadog APM + AWS X-Ray (optional)**

| Tool | Use Case |
|------|----------|
| **Datadog APM** | Distributed tracing for microservices, service dependency map |
| **AWS X-Ray** | Tracing for AWS SDK calls (RDS, S3, SQS, etc.) — complement to Datadog |

**Agents:**
- **Fluent Bit:** DaemonSet, log forwarding to CloudWatch + OpenSearch
- **Datadog Agent:** DaemonSet, metrics/traces/logs to Datadog SaaS (US3 region)
- **Prometheus Node Exporter:** DaemonSet, node-level metrics
- **Kube-state-metrics:** Deployment, K8s object metrics (pods, deployments, etc.)

**Observability Architecture:**

```mermaid
graph TB
    subgraph "EKS Cluster"
        PODS[Application Pods<br/>stdout/stderr logs]
        NODES[Worker Nodes<br/>system logs]
        API2[Kubernetes API<br/>audit logs]
    end
    
    subgraph "Observability Agents (DaemonSets)"
        FB2[Fluent Bit]
        DD2[Datadog Agent]
        NE[Node Exporter]
        KSM[Kube-State-Metrics]
    end
    
    subgraph "AWS Services"
        CW2[CloudWatch Logs<br/>30d retention]
        CWM[CloudWatch Metrics<br/>Container Insights]
    end
    
    subgraph "External Services"
        DATADOG2[Datadog SaaS<br/>Metrics, APM, Logs]
        PROM2[Prometheus<br/>On-Cluster TSDB]
        GRAF[Grafana<br/>Dashboards]
        OS2[OpenSearch<br/>Audit Logs, SIEM]
    end
    
    PODS -->|logs| FB2
    NODES -->|logs| FB2
    API2 -->|audit| FB2
    
    FB2 -->|application logs| CW2
    FB2 -->|audit logs| OS2
    
    PODS -->|metrics, traces| DD2
    DD2 --> DATADOG2
    
    NODES --> NE
    API2 --> KSM
    NE --> PROM2
    KSM --> PROM2
    
    PROM2 --> GRAF
    
    NODES --> CWM
    
    style FB2 fill:#4FC3F7
    style DD2 fill:#632CA6
    style CW2 fill:#FF9900
    style DATADOG2 fill:#632CA6
    style OS2 fill:#005EB8
```

**Alerting:**
- **Datadog Monitors:** Application-level alerts (error rate, latency p95, service down)
- **CloudWatch Alarms:** Infrastructure alerts (node CPU >80%, disk >85%, pod crash loop)
- **PagerDuty:** Incident routing (critical alerts → on-call engineer)

**See:** ADR-006 (Observability Stack)

### 3.6 Multi-Tenancy & Isolation

**Tenant Model:**
- **10 application teams** currently, scaling to **20+**
- Each team owns **1+ namespaces** (e.g., `team-payments-prod`, `team-accounts-prod`)
- Platform team owns **platform namespaces** (`kube-system`, `karpenter`, `argocd`, `monitoring`, `security`)

**Isolation Level: Medium** (quotas, PSA, Kyverno, optional node pools)

| Isolation Mechanism | Implementation |
|---------------------|----------------|
| **Namespace isolation** | NetworkPolicies (default deny ingress, allow only from ingress controller + same namespace + platform) |
| **Resource quotas** | Per-namespace CPU/memory quotas (e.g., `requests.cpu: 20`, `requests.memory: 40Gi`, `persistentvolumeclaims: 5`) |
| **LimitRanges** | Default requests/limits for pods (prevent unbounded resource usage) |
| **PSA** | `restricted` mode enforced in tenant namespaces |
| **Kyverno policies** | Require labels, block privileged containers, enforce image sources (ECR only) |
| **RBAC** | Namespace-scoped roles (developers cannot access other teams' namespaces) |
| **Node pools (optional)** | Separate Karpenter NodePools for high-sensitivity workloads (Restricted data) with taints |

**Hard Isolation (Restricted Data Workloads):**

For workloads handling **Restricted data** (PII, payment data, credentials):
- **Dedicated Karpenter NodePool** with taint `data-classification=restricted:NoSchedule`
- **Instance Metadata Service (IMDS) v2** required (enforce via launch template)
- **Separate Security Group** (tighter egress rules, no internet access)
- **Enhanced audit logging** (OpenSearch with separate index, 90-day retention)
- **mTLS consideration** (service mesh or app-level encryption for service-to-service)

**Tenant Onboarding (Automated):**

```mermaid
sequenceDiagram
    participant DEV as Developer
    participant GIT as Git Repository
    participant ARGOCD as ArgoCD
    participant K8S as Kubernetes API
    participant KYVERNO as Kyverno
    
    DEV->>GIT: Create namespace manifest<br/>(with labels: team, cost-center)
    GIT->>ARGOCD: Git push triggers sync
    ARGOCD->>K8S: Apply namespace
    K8S->>KYVERNO: Namespace created event
    KYVERNO->>K8S: Generate RBAC RoleBinding
    KYVERNO->>K8S: Generate ResourceQuota
    KYVERNO->>K8S: Generate LimitRange
    KYVERNO->>K8S: Generate NetworkPolicy
    KYVERNO->>K8S: Generate ExternalSecret<br/>(team-specific SecretStore)
    K8S-->>DEV: Namespace ready for workload deployment
```

**Kyverno Generate Policies:**
1. **RBAC:** `RoleBinding` granting team AD group `edit` access to their namespace
2. **ResourceQuota:** CPU/memory limits based on team tier (e.g., tier-1: 50 CPU, tier-2: 20 CPU)
3. **LimitRange:** Default pod requests (cpu: 100m, memory: 128Mi), max limits (cpu: 4, memory: 8Gi)
4. **NetworkPolicy:** Default deny ingress, allow from `ingress-nginx`, allow DNS
5. **ExternalSecret:** Team-specific `SecretStore` pointing to Secrets Manager path `/eks/tenants/<team>/`

**Cost Attribution: Kubecost + Labels**

| Label | Purpose | Example |
|-------|---------|---------|
| `team` | Team identifier | `payments`, `accounts`, `fraud-detection` |
| `cost-center` | Finance chargeback code | `CC-1001`, `CC-1002` |
| `environment` | Environment tier | `production`, `staging`, `development` |
| `app.kubernetes.io/name` | Application name | `payment-api`, `wallet-service` |

**Kubecost aggregation:**
- Per-namespace cost reports (CPU, memory, storage, network)
- Spot savings visibility (per team)
- Idle resource reporting (right-sizing recommendations)
- Monthly CSV export to finance system

**See:** ADR-007 (Multi-Tenancy & Isolation)

---

## 4. Integration Points

### 4.1 CI/CD: GitLab CI

**Pipeline stages:**
1. **Build:** Docker image build (multi-stage, distroless base images)
2. **Scan:** Push to Harbor → Trivy scan + cosign sign → Replicate to ECR
3. **Test:** Unit tests, integration tests (Testcontainers for DB)
4. **Deploy:** Update Helm chart values in Git → ArgoCD auto-sync

**GitLab Runner:**
- **Location:** EKS cluster (DinD mode or Kaniko for image builds)
- **IAM:** Pod Identity role for cross-account access (ECR push, Secrets Manager read, Parameter Store read)
- **Networking:** Egress via NAT Gateway (access to GitLab SaaS, Harbor, external APIs)

**Security:**
- Secrets (registry credentials, AWS IAM) stored in GitLab CI variables (masked, protected branches only)
- No secrets in Git repository (exfiltrated via ESO at runtime)
- Image scanning gate: Block deploy if Critical CVEs found

### 4.2 Container Registry: ECR + Harbor

**Flow:**
1. **GitLab CI** builds image → pushes to **Harbor** (governance layer)
2. **Harbor** scans with Trivy → signs with cosign → replicates to **ECR**
3. **EKS** pulls from **ECR** at runtime (faster, lower latency than external Harbor)

**Why Harbor?**
- **Vulnerability scanning:** Trivy integration, policy enforcement (block Critical CVEs)
- **Image signing:** cosign (verify provenance, supply chain security)
- **Audit trail:** Who pushed what image, when
- **RBAC:** Per-project access control (teams cannot see other teams' images)

**Why ECR for runtime?**
- **Performance:** Lower latency (same region as EKS)
- **Cost:** No egress charges (VPC endpoint)
- **IAM integration:** Pull permissions via Pod Identity (no registry credentials in pods)

### 4.3 GitOps: ArgoCD

**Deployment:**
- **Namespace:** `argocd` (platform namespace)
- **HA:** 3 replicas (application-controller, server, repo-server) spread across AZs
- **IAM:** Pod Identity role (manage K8s resources, read Git repo, read Secrets Manager for repo credentials)
- **Ingress:** Internal ALB (restricted to corporate VPN CIDR) — ArgoCD UI not public

**App-of-Apps Pattern:**
- **Root app:** `platform-bootstrap` → deploys all platform addons (Karpenter, LBC, ESO, Kyverno, observability)
- **Tenant apps:** `ApplicationSet` per team (auto-generates `Application` per namespace)

**Sync Policy:**
- **Automated sync:** Enabled (Git → cluster within 3 min)
- **Self-heal:** Enabled (revert manual kubectl changes)
- **Prune:** Enabled (delete resources removed from Git)

**See:** ADR-004 (Addon Management Pattern)

### 4.4 Secrets Management

**Flow:**
1. Secrets stored in **AWS Secrets Manager** (KMS-encrypted, per-team path: `/eks/tenants/<team>/`)
2. **ESO** syncs to **Kubernetes Secret** objects (one `ExternalSecret` per secret)
3. Pods mount secrets as **environment variables** or **volumes**

**Rotation:**
- Secrets Manager rotation enabled (30-day rotation for DB passwords, API keys)
- ESO `refreshInterval: 1m` (eventual consistency)

**Break-glass:**
- Platform team IAM role has KMS decrypt + Secrets Manager read for all secrets (audit logged)
- MFA required for console access

### 4.5 Externalized Data Services

**Connectivity from EKS:**

| Service | Endpoint Type | Security |
|---------|--------------|----------|
| **RDS / Aurora** | Private (VPC) | Security Group (allow 5432/3306 from worker node SG), IAM DB authentication supported, KMS encryption |
| **ElastiCache** | Private (VPC) | Security Group (allow 6379 from worker node SG), in-transit encryption (TLS), auth token |
| **MSK** | Private (VPC) | Security Group (allow 9092/9094 from worker node SG), IAM authentication, TLS encryption |
| **S3** | VPC endpoint | IAM policy (least privilege per Pod Identity role), KMS encryption, bucket policies |
| **OpenSearch** | Private (VPC) | Security Group, fine-grained access control (IAM), TLS, KMS encryption |

**Why externalized:**
- **Durability:** AWS-managed backups, multi-AZ HA
- **Compliance:** PCI-DSS, SOC2 controls easier to demonstrate (managed service responsibility)
- **Operations:** No Kubernetes operator complexity, automated patching

---

## 5. Operational Considerations

### 5.1 Availability & Resilience

**Target SLA:** 99.9% - 99.95% for production workloads

**HA Design:**
- **Control plane:** EKS-managed multi-AZ (AWS SLA: 99.95%)
- **Worker nodes:** Spread across 3 AZs (topology spread constraints)
- **Ingress:** ALB multi-AZ (AWS-managed)
- **Stateful services:** RDS Multi-AZ, ElastiCache cluster mode, MSK multi-AZ

**Pod Disruption Budgets (PDBs):**
- **Critical services:** `minAvailable: 2` (always 2+ replicas running)
- **Non-critical:** `minAvailable: 1` or `maxUnavailable: 1`

**Topology Spread Constraints:**
```yaml
topologySpreadConstraints:
- maxSkew: 1
  topologyKey: topology.kubernetes.io/zone
  whenUnsatisfiable: DoNotSchedule
  labelSelector:
    matchLabels:
      app: payment-api
```

**Health Probes:**
- **Liveness:** Restart unhealthy pods (HTTP `/health/live`, initial delay 30s)
- **Readiness:** Remove from service endpoints (HTTP `/health/ready`, initial delay 10s)
- **Startup:** Allow slow-starting apps (HTTP `/health/startup`, failure threshold 30, period 10s)

### 5.2 Disaster Recovery

**Strategy: Backup/Restore (baseline) + Pilot Light (optional, future)**

**Backup/Restore (RTO: <4 hours, RPO: <1 hour):**

| Component | Backup Method | Frequency | Retention |
|-----------|--------------|-----------|-----------|
| **Cluster state** | Velero (S3 bucket, KMS-encrypted) | Hourly | 30 days |
| **Persistent volumes** | Velero + EBS snapshots | Hourly | 30 days |
| **RDS** | Automated backups + manual snapshots | Continuous backups (PITR), daily snapshots | 30 days |
| **S3** | Cross-region replication | Real-time | N/A (immutable) |
| **GitOps configs** | Git repository | N/A (source of truth) | N/A |

**Recovery procedure:**
1. Provision new EKS cluster in ap-southeast-1 or secondary region (Terraform)
2. Restore Velero backup (cluster state, ConfigMaps, Secrets)
3. Restore RDS from snapshot (or promote read replica in secondary region)
4. Update DNS (Route 53 weighted routing or failover)
5. ArgoCD re-syncs workloads from Git (GitOps self-heal)

**Pilot Light (RTO: <30 minutes, RPO: <5 minutes):**

Warm standby cluster in **ap-southeast-2 (Sydney)**:
- Scaled-down EKS cluster (1 node per AZ, no workloads running)
- RDS read replica (continuous replication)
- S3 cross-region replication (real-time)
- DNS failover (Route 53 health checks)

**Activation:**
1. Scale up Karpenter in secondary cluster (workloads auto-deploy via ArgoCD)
2. Promote RDS read replica to primary
3. Flip Route 53 DNS to secondary region ALB

**Cost:** ~30% of primary cluster (worth it if RTO <1hr is business-critical)

**See:** ADR-008 (Disaster Recovery Strategy)

### 5.3 Upgrades & Maintenance

**EKS Version Lifecycle:**
- **Standard support:** 14 months (free)
- **Extended support:** +12 months (additional cost, security patches only)
- **Auto-upgrade:** If not upgraded by end of extended support, AWS auto-upgrades to oldest extended version

**Upgrade Cadence:**
- Upgrade within **6 months of new K8s version release** (stay in first half of standard support)
- Current: EKS 1.36 (released Feb 2026, standard support until Apr 2027)
- Next: EKS 1.37 (expected Aug 2026, plan upgrade by Feb 2027)

**Upgrade Process (In-Place):**
1. **Pre-upgrade checklist:**
   - Review EKS release notes (API deprecations, breaking changes)
   - Update client tools (kubectl, helm, awscli)
   - Test addons compatibility in dev environment
   - Backup cluster state (Velero)
   - Notify stakeholders (maintenance window scheduled)

2. **Upgrade control plane:**
   - `eksctl upgrade cluster` or Terraform `aws_eks_cluster` version update
   - Control plane upgrade takes ~15 min (rolling, no downtime)

3. **Upgrade addons:**
   - Update EKS-managed addons (vpc-cni, kube-proxy, coredns) — EKS handles compatibility
   - Update self-managed addons via ArgoCD (Karpenter, LBC, ESO, Kyverno)

4. **Upgrade worker nodes:**
   - **Karpenter:** Set `spec.template.spec.kubelet.kubernetesVersion: 1.37` in NodePool → Karpenter drifts old nodes, provisions new ones
   - **MNG:** Rolling update (max unavailable: 1) — EKS drains nodes gracefully

5. **Post-upgrade validation:**
   - API server health (`kubectl get --raw /healthz`)
   - Addon health (`kubectl get pods -A`, check for CrashLoopBackOff)
   - Workload health (smoke tests, integration tests)
   - PDB validation (ensure min replicas maintained during node refresh)

**Maintenance Windows:**
- **Production:** Sunday 02:00-06:00 SGT (lowest traffic)
- **Staging:** Thursday 20:00-22:00 SGT
- **Dev:** Anytime (no scheduled window)

**See:** ADR-009 (Upgrade Strategy)

### 5.4 Scaling

**Vertical Scaling (Right-Sizing):**
- **VPA (Vertical Pod Autoscaler):** Recommend requests/limits based on historical usage (recommendation mode, not auto-update)
- **Manual review:** Quarterly right-sizing exercise (Kubecost recommendations)

**Horizontal Scaling (Pods):**

| Workload Type | Autoscaler | Metric |
|--------------|-----------|--------|
| **Sync APIs** | HPA | CPU >70%, memory >80%, custom (requests/sec from Datadog) |
| **Async workers** | KEDA | SQS queue depth, Kafka consumer lag, custom metrics |
| **CronJobs** | Static | No autoscaling (fixed schedule) |

**Node Scaling:**
- **Karpenter:** Watches unschedulable pods → provisions nodes in <60s
- **Consolidation:** Bins pack pods onto fewer nodes during scale-down (30s idle threshold)
- **Expiration:** Nodes auto-refresh after 7 days (patching, AMI updates)

### 5.5 Cost Optimization

**Current optimizations:**
- **Karpenter consolidation:** 20-30% savings (bin-packing, Spot utilization)
- **Spot instances:** 80% of capacity on Spot (60-90% discount vs On-Demand)
- **VPC endpoints:** Eliminate NAT Gateway charges for AWS service traffic
- **gp3 EBS:** 20% cheaper than gp2 (default in EKS 1.31+)

**Future optimizations:**
- **Graviton (ARM):** 20-30% cost savings for compatible workloads (x86 → ARM migration roadmap)
- **Savings Plans:** Compute Savings Plans for baseline On-Demand capacity (up to 66% discount)
- **S3 Intelligent-Tiering:** Auto-move infrequently accessed logs to cheaper storage tiers

**Cost monitoring:**
- **Kubecost:** Per-namespace cost allocation, Spot savings visibility, idle resource reports
- **AWS Cost Explorer:** Tag-based cost allocation (eks:cluster-name, team, environment)
- **Monthly review:** Finance chargeback reports, right-sizing recommendations

---

## 6. Customization Requirements

### 6.1 Proxy Configuration

**HTTP Proxy Injection:**

Node-level (launch template user data):
```bash
export HTTP_PROXY=http://proxy.example.com:3128
export HTTPS_PROXY=http://proxy.example.com:3128
export NO_PROXY=169.254.169.254,.eks.amazonaws.com,.ec2.internal,localhost,127.0.0.1,10.100.0.0/16,172.20.0.0/16
```

Pod-level (Kyverno mutation policy):
```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: inject-proxy-env
spec:
  rules:
  - name: add-proxy-vars
    match:
      resources:
        kinds:
        - Pod
        namespaces:
        - team-*  # Only tenant namespaces
    mutate:
      patchStrategicMerge:
        spec:
          containers:
          - (name): "*"
            env:
            - name: HTTP_PROXY
              value: "http://proxy.example.com:3128"
            - name: HTTPS_PROXY
              value: "http://proxy.example.com:3128"
            - name: NO_PROXY
              value: "169.254.169.254,.eks.amazonaws.com,localhost,127.0.0.1,10.100.0.0/16,172.20.0.0/16"
```

**NO_PROXY list:**
- `169.254.169.254` (EC2 metadata service)
- `.eks.amazonaws.com`, `.ec2.internal` (AWS internal DNS)
- `10.100.0.0/16` (VPC CIDR)
- `172.20.0.0/16` (K8s service CIDR)
- `localhost`, `127.0.0.1` (loopback)

### 6.2 VPC Endpoint Strategy

**Phase 1 (Day 1):** Gateway endpoints (no cost)
- S3 (required for Karpenter AMI pull, Velero backups)
- DynamoDB (if used for state locking)

**Phase 2 (Month 1):** Interface endpoints (cost: ~$7/endpoint/month)
- ECR API (com.amazonaws.ap-southeast-1.ecr.api)
- ECR DKR (com.amazonaws.ap-southeast-1.ecr.dkr)
- Secrets Manager (com.amazonaws.ap-southeast-1.secretsmanager)
- STS (com.amazonaws.ap-southeast-1.sts)
- CloudWatch Logs (com.amazonaws.ap-southeast-1.logs)
- EC2 (com.amazonaws.ap-southeast-1.ec2) — Karpenter instance launches

**Phase 3 (Month 3+):** Expand as NAT costs grow
- CloudWatch Monitoring (com.amazonaws.ap-southeast-1.monitoring)
- SSM (com.amazonaws.ap-southeast-1.ssm) — Session Manager for node access
- KMS (com.amazonaws.ap-southeast-1.kms) — If heavy key usage

**Cost/benefit:** Interface endpoint ($7/mo) vs NAT Gateway data processing ($0.045/GB) → Break-even at ~155 GB/month per endpoint

### 6.3 Compliance Logging

**Audit Log Pipeline:**

```mermaid
graph LR
    API3[EKS API Server<br/>Audit Logs]
    CW3[CloudWatch Logs<br/>30d retention]
    FB3[Fluent Bit<br/>DaemonSet]
    OS3[OpenSearch<br/>90d retention]
    SIEM[SIEM Tool<br/>Splunk/QRadar]
    
    API3 --> CW3
    CW3 --> FB3
    FB3 --> OS3
    OS3 --> SIEM
    
    style CW3 fill:#FF9900
    style OS3 fill:#005EB8
```

**Audit policy (EKS control plane logging):**
- **API server logs:** All API requests (create, update, delete, get)
- **Audit logs:** All authenticated requests, request/response payloads (Metadata level)
- **Authenticator logs:** IAM authentication events
- **Controller manager, scheduler logs:** Control plane component activity

**Retention:**
- **CloudWatch:** 30 days (compliance baseline)
- **OpenSearch:** 90 days (extended audit trail for incident investigation)
- **S3 archive:** 7 years (regulatory requirement, compressed, Glacier Deep Archive)

**SIEM Integration:**
- OpenSearch → Splunk/QRadar/Sentinel via HTTPS forwarder
- Alerts: Failed authentication (>5/min), privileged pod creation, secret access, RBAC changes

### 6.4 PII Scrubbing

**Log Sanitization:**

Fluent Bit filter (Lua script):
```lua
function redact_pii(tag, timestamp, record)
    -- Redact credit card numbers
    if record["log"] then
        record["log"] = string.gsub(record["log"], "%d%d%d%d%-%d%d%d%d%-%d%d%d%d%-%d%d%d%d", "****-****-****-****")
        -- Redact emails
        record["log"] = string.gsub(record["log"], "[%w%.%-]+@[%w%.%-]+", "REDACTED@REDACTED")
        -- Redact phone numbers
        record["log"] = string.gsub(record["log"], "%+%d%d%d%d%d%d%d%d%d%d+", "+**********")
    end
    return 2, timestamp, record
end
```

**Application-level:**
- Structured logging (JSON) with `sensitive: true` field → filtered out by Fluent Bit
- Never log: passwords, tokens, API keys, full credit card numbers, SSNs

---

## 7. Deployment Phases

### Phase 1: Foundation (Weeks 1-2)
- [ ] Provision VPC, subnets, NAT Gateways, VPC endpoints (Terraform)
- [ ] Create EKS cluster (control plane, KMS key for etcd encryption)
- [ ] Deploy Karpenter (initial x86 NodePool)
- [ ] Deploy VPC CNI with Prefix Delegation
- [ ] Configure IAM (Pod Identity, access entries)
- [ ] Deploy core addons (CoreDNS, kube-proxy, EBS CSI driver)

### Phase 2: Platform Services (Weeks 3-4)
- [ ] Deploy ArgoCD (app-of-apps pattern)
- [ ] Deploy AWS Load Balancer Controller
- [ ] Deploy External Secrets Operator
- [ ] Deploy Kyverno (validation + generation policies)
- [ ] Deploy observability stack (Fluent Bit, Datadog Agent, Prometheus, Kube-state-metrics)
- [ ] Configure CloudWatch log groups (KMS encryption)

### Phase 3: Security Hardening (Week 5)
- [ ] Enable Pod Security Admission (PSA restricted for tenants)
- [ ] Deploy NetworkPolicies (Calico)
- [ ] Configure Security Groups
- [ ] Enable EKS audit logging
- [ ] Deploy OpenSearch for audit logs
- [ ] Configure Harbor integration (image scanning, signing)

### Phase 4: Multi-Tenancy (Week 6)
- [ ] Create tenant namespace templates (Kyverno generate policies)
- [ ] Deploy Kubecost (cost attribution)
- [ ] Onboard first pilot team (manual)
- [ ] Test automated onboarding (ApplicationSets)
- [ ] Validate RBAC (teams cannot access other namespaces)

### Phase 5: Pilot Workloads (Weeks 7-8)
- [ ] Migrate non-critical services (dev environment)
- [ ] Load testing (validate HPA, Karpenter scaling)
- [ ] Observability validation (Datadog dashboards, CloudWatch alarms)
- [ ] DR drill (Velero backup/restore)
- [ ] Security audit (CIS EKS Benchmark scan)

### Phase 6: Production Rollout (Weeks 9-12)
- [ ] Migrate critical services (blue-green cutover)
- [ ] Compliance validation (PCI-DSS, SOC2 controls audit)
- [ ] Runbook creation (incident response, upgrade procedures)
- [ ] Team training (platform team + tenant teams)
- [ ] Go-live signoff

---

## 8. Success Metrics

| Metric | Target | Measurement |
|--------|--------|-------------|
| **Availability** | 99.9% - 99.95% | CloudWatch ServiceLevelObjective (SLO) dashboard |
| **Deployment frequency** | 10+ deploys/day/team | ArgoCD sync metrics |
| **Mean time to recovery (MTTR)** | <15 min | PagerDuty incident duration |
| **Cost per pod/month** | <$10 | Kubecost per-namespace reports |
| **Spot utilization** | >70% | Karpenter metrics (spot vs on-demand) |
| **Pod startup time** | <30s (p95) | Prometheus `kubelet_pod_start_duration_seconds` |
| **Security scan pass rate** | 100% (no Critical CVEs) | Harbor scan reports |
| **Tenant onboarding time** | <10 min (automated) | Manual stopwatch (until self-service portal built) |
| **Compliance audit findings** | 0 Critical, <5 Medium | Annual SOC2 / PCI-DSS audit reports |

---

## 9. References

- **Architecture Decision Records:** See `architecture/architecture-decision-records/ADR-*.md`
- **Security Architecture:** See `architecture/security-architecture.md`
- **Validation Report:** See `appendices/architecture-integration-validation.md` (Stage 3)
- **Quality Score Sheets:** See `appendices/iterations/score-sheet-iteration-*.md` (Stage 4)
- **Input Assessment:** See `appendices/input-assessment-analysis.md` (Stage 1)

**External References:**
- [EKS Best Practices Guide](https://aws.github.io/aws-eks-best-practices/)
- [EKS Documentation](https://docs.aws.amazon.com/eks/)
- [Karpenter Documentation](https://karpenter.sh/docs/)
- [ArgoCD Documentation](https://argo-cd.readthedocs.io/)
- [CIS EKS Benchmark](https://www.cisecurity.org/benchmark/kubernetes)
- [PCI-DSS v4.0](https://www.pcisecuritystandards.org/)

---

## Document Approval

| Role | Name | Date | Status |
|------|------|------|--------|
| **Architecture Lead** | APEX EKS Design Agent | 2026-06-08 | ✅ Draft Complete |
| **Security Architect** | TBD | Pending | ⏳ Pending Review |
| **Platform Engineering Lead** | TBD | Pending | ⏳ Pending Review |
| **Compliance Officer** | TBD | Pending | ⏳ Pending Review |
| **Finance (Cost Review)** | TBD | Pending | ⏳ Pending Review |

**Next stage:** Generate ADRs (Stage 2 continued), then proceed to Stage 3 validation.
