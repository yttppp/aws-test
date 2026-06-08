# ADR-004: Addon Management Pattern

| Status | Accepted |
|--------|----------|
| **Date** | 2026-06-08 |
| **Deciders** | Platform Architecture Team, SRE Team |
| **Technical Story** | Select addon management pattern for EKS platform services (observability, security, autoscaling, ingress) aligned with GitOps investment |

---

## Context

EKS clusters require **20+ addons** for production readiness:
- **AWS-native:** VPC CNI, kube-proxy, CoreDNS, EBS CSI driver, AWS Load Balancer Controller
- **Autoscaling:** Karpenter
- **Security:** Kyverno, External Secrets Operator, Calico
- **Observability:** Prometheus, Grafana, Datadog Agent, Fluent Bit
- **GitOps:** ArgoCD

We must choose an **addon management pattern** that:
- Aligns with existing **ArgoCD investment** (already selected for application deployments)
- Supports **GitOps** (declarative, version-controlled, auditable)
- Enables **multi-environment consistency** (prod, staging, dev)
- Allows **platform team control** (app teams cannot modify platform addons)
- Works with **Terraform** (AWS infrastructure provisioning: VPC, EKS, IAM, KMS)

**Pattern options (from eks-build skill):**
1. **Pattern 1:** Terraform-only (Terraform manages both AWS resources + K8s addons via Helm provider)
2. **Pattern 2a:** ArgoCD + Terraform (Terraform for AWS resources, ArgoCD for K8s addons)
3. **Pattern 2b:** ArgoCD + ACK (K8s-native, AWS resources via ACK controllers, ArgoCD for everything)

---

## Decision

**We will use Pattern 2a: ArgoCD + Terraform**

- **Terraform:** Manages AWS resources (VPC, EKS cluster, node groups, IAM roles, KMS keys, Security Groups)
- **ArgoCD:** Manages Kubernetes addons (Karpenter, LBC, ESO, Kyverno, observability stack)

---

## Alternatives Considered

### Pattern 1: Terraform-Only

**How it works:**
- Terraform Helm provider deploys K8s addons (Helm charts)
- Single tool for AWS + K8s resources
- Pipeline: `terraform plan` → `terraform apply` → provisions AWS + installs Helm charts

**Pros:**
- ✅ **Single tool:** No need to learn ArgoCD, simpler mental model
- ✅ **Atomic:** Terraform state tracks both AWS resources + addons (single source of truth)
- ✅ **Approval workflow:** Terraform plan output = full diff (AWS + K8s changes)

**Cons:**
- ❌ **Not GitOps-native:** Terraform apply = imperative (not declarative sync like ArgoCD)
- ❌ **No self-healing:** If someone `kubectl deletes` an addon, Terraform doesn't auto-restore (must re-run `terraform apply`)
- ❌ **Pipeline coupling:** Every addon change requires Terraform pipeline run (slow, heavyweight)
- ❌ **State drift:** Kubernetes resources modified outside Terraform (e.g., `kubectl edit`) = undetected drift until next `terraform plan`
- ❌ **No app-of-apps:** Cannot use ArgoCD's app-of-apps pattern (powerful for multi-env, multi-tenant)
- ❌ **Wastes ArgoCD investment:** We already chose ArgoCD for app deployments — not using it for addons = duplication

**Verdict:** **Conflicts with GitOps philosophy.** We already have ArgoCD — not using it for platform addons wastes its value.

---

### Pattern 2a: ArgoCD + Terraform (CHOSEN)

**How it works:**
- **Terraform:** Provisions AWS resources (VPC, EKS, IAM, node groups)
- **ArgoCD (on-cluster):** Watches Git repo → syncs K8s addons (Helm/Kustomize)
- **Clear boundary:** Terraform stops at K8s API, ArgoCD takes over inside cluster

**Terraform responsibilities:**
- VPC, subnets, route tables, NAT Gateways, VPC endpoints
- EKS cluster (control plane, KMS encryption, logging)
- IAM roles (node role, Pod Identity roles, IRSA roles)
- Managed Node Groups (platform services MNG)
- KMS keys, Security Groups
- **Initial ArgoCD bootstrap** (Terraform Helm provider installs ArgoCD only, then hands off)

**ArgoCD responsibilities:**
- Karpenter (NodePools, EC2NodeClass)
- AWS Load Balancer Controller (Helm chart)
- External Secrets Operator (Helm chart)
- Kyverno (Helm chart + ClusterPolicies)
- Calico (Helm chart + NetworkPolicies)
- Observability stack (Prometheus, Grafana, Datadog Agent, Fluent Bit)
- Tenant namespace templates (ApplicationSets)

**App-of-Apps Pattern:**
```
Root App: platform-bootstrap (ArgoCD Application)
├── Karpenter (sub-app)
├── AWS LBC (sub-app)
├── ESO (sub-app)
├── Kyverno (sub-app)
├── Calico (sub-app)
├── Observability (sub-app)
│   ├── Prometheus
│   ├── Grafana
│   ├── Datadog Agent
│   └── Fluent Bit
└── Tenant Namespaces (ApplicationSet, auto-generated per team)
```

**Pros:**
- ✅ **GitOps-native:** Declarative, Git = source of truth, auto-sync (3 min), self-heal
- ✅ **Separation of concerns:** Terraform = AWS infra (long-lived, infrequent changes), ArgoCD = K8s addons (frequent updates, security patches)
- ✅ **Fast addon updates:** Change Helm chart version in Git → ArgoCD syncs in <3 min (no Terraform pipeline run)
- ✅ **Self-healing:** If addon deleted, ArgoCD restores within 3 min
- ✅ **Multi-environment:** Same ArgoCD app structure across prod/staging/dev (Git branches or overlays)
- ✅ **App-of-apps:** Manage 20+ addons as a single root Application (easier to reason about dependencies)
- ✅ **Audit trail:** ArgoCD tracks every sync (who changed what, when, Git commit SHA)
- ✅ **Aligns with existing investment:** ArgoCD already chosen for app deployments — extend to platform addons
- ✅ **Platform vs tenant isolation:** Platform addons in `argocd` namespace (restricted access), tenant apps in team namespaces

**Cons:**
- ❌ **Two tools:** Learn both Terraform (AWS) + ArgoCD (K8s)
- ❌ **Bootstrap chicken-and-egg:** Must use Terraform to install ArgoCD first, then ArgoCD takes over (minor complexity)
- ❌ **Drift between tools:** Terraform state (AWS) + ArgoCD state (K8s) = two sources of truth (but clear boundary mitigates this)

**Verdict:** **Best fit for GitOps-mature teams.** We already committed to ArgoCD for apps — extending to addons maximizes value.

---

### Pattern 2b: ArgoCD + ACK (AWS Controllers for Kubernetes)

**How it works:**
- **ArgoCD:** Manages K8s resources (apps + addons + AWS resources via ACK CRDs)
- **ACK:** K8s controllers that provision AWS resources (e.g., `RDSInstance` CRD → creates RDS)
- **No Terraform:** 100% Kubernetes-native (everything in Git, applied via ArgoCD)

**Example:** Create RDS via ACK
```yaml
apiVersion: rds.services.k8s.aws/v1alpha1
kind: DBInstance
metadata:
  name: payments-db
spec:
  dbInstanceClass: db.r6i.xlarge
  engine: postgres
  engineVersion: "15.4"
  allocatedStorage: 100
  masterUsername: admin
  masterUserPassword:
    namespace: team-payments-prod
    name: db-password
    key: password
```

**Pros:**
- ✅ **Fully K8s-native:** Single source of truth (Git → ArgoCD → K8s), no Terraform
- ✅ **Unified workflow:** Same GitOps process for apps, addons, and AWS resources
- ✅ **Self-healing:** ArgoCD reconciles AWS resources (if someone manually modifies RDS in console, ACK reverts)

**Cons:**
- ❌ **ACK maturity varies:** Some controllers (S3, IAM, RDS) are GA, others (VPC, EKS) are experimental/beta (risk)
- ❌ **Terraform ecosystem loss:** Lose Terraform modules (e.g., `terraform-aws-modules/vpc/aws`), state locking, plan/apply workflow
- ❌ **Complex AWS resources:** VPC design (subnets, route tables, NACLs) in YAML CRDs = verbose, error-prone vs Terraform HCL
- ❌ **Team expertise:** Platform team already knows Terraform (AWS standard), ACK = new learning curve
- ❌ **Compliance audit:** Auditors familiar with Terraform state (industry standard), ACK CRDs = less proven for regulated environments
- ❌ **Blast radius:** ArgoCD auto-sync can accidentally delete AWS resources (e.g., someone removes `DBInstance` YAML → ACK deletes RDS) — Terraform's plan/apply gate prevents this

**Verdict:** **Too risky for financial services.** ACK is powerful but immature for production-critical AWS infrastructure (VPC, EKS, IAM). Terraform is battle-tested, compliance-audited, and industry standard.

---

## Rationale

**Why Pattern 2a wins:**

1. **GitOps maturity:** We already chose ArgoCD for application deployments (ADR requirement). Using it for addons = **consistent workflow** (Git PR → approve → auto-sync). Not using ArgoCD for addons = wasted investment.

2. **Separation of concerns:**
   - **AWS infrastructure** (VPC, EKS, IAM): Long-lived, infrequent changes, requires AWS expertise → **Terraform** (right tool)
   - **K8s addons** (Karpenter, Kyverno, observability): Frequent security patches, version upgrades → **ArgoCD** (fast sync, no Terraform pipeline overhead)

3. **Self-healing:** Financial services platform = 99.9% availability target. If someone accidentally `kubectl deletes` Karpenter (human error, runbook mistake), **ArgoCD restores it in <3 min automatically**. Terraform requires manual `terraform apply` (human must notice drift, re-run pipeline).

4. **Fast addon updates:** Security vulnerability in Kyverno? Change Helm chart version in Git (`1.18.0` → `1.18.1`) → ArgoCD syncs in <3 min. **No Terraform pipeline run** (saves 10-15 min, critical for incident response).

5. **Multi-environment consistency:** Same ArgoCD app structure across prod/staging/dev:
   ```
   platform-addons/
   ├── base/               # Shared Helm values
   ├── overlays/
   │   ├── prod/          # Prod-specific (replicas: 3, resources: high)
   │   ├── staging/       # Staging (replicas: 2, resources: medium)
   │   └── dev/           # Dev (replicas: 1, resources: low)
   ```
   **Kustomize overlays** = DRY (Don't Repeat Yourself), easier to maintain than separate Terraform workspaces.

6. **Audit trail:** PCI-DSS, SOC2 require **change audit logs**. ArgoCD tracks every sync (Git commit SHA, user who approved PR, timestamp). Terraform CloudWatch logs work but ArgoCD UI is richer (visual diff, rollback, sync status).

7. **Compliance:** Terraform for AWS resources = **auditor-friendly** (Terraform state = infrastructure manifest, industry standard). ArgoCD for K8s addons = **GitOps best practice** (CNCF standard, proven at scale).

**Why not Pattern 1 (Terraform-only)?**

Terraform Helm provider = **anti-pattern for GitOps**. Problems:
- Every addon change = Terraform pipeline run (heavyweight, slow)
- No self-healing (manual drift detection)
- State coupling (AWS resources + K8s addons in same Terraform state = blast radius)

**Why not Pattern 2b (ArgoCD + ACK)?**

ACK is **too immature** for production AWS infrastructure:
- VPC, EKS, IAM controllers = experimental/beta (risk for financial services)
- Terraform ecosystem (modules, state, plan/apply) = **compliance standard**, proven at scale
- ACK auto-sync = **dangerous** for AWS resources (accidental delete RDS = data loss)

**Decision matrix:**

| Requirement | Pattern 1 (Terraform) | Pattern 2a (ArgoCD + TF) | Pattern 2b (ArgoCD + ACK) |
|-------------|---------------------|------------------------|--------------------------|
| **GitOps-native** | ❌ | ✅ | ✅ |
| **Self-healing** | ❌ | ✅ | ✅ |
| **Fast addon updates** | ❌ | ✅ | ✅ |
| **Terraform maturity (AWS)** | ✅ | ✅ | ❌ |
| **Compliance audit-ready** | ✅ | ✅ | ⚠️ |
| **Team expertise** | ✅ | ✅ | ❌ |
| **Separation of concerns** | ❌ | ✅ | ⚠️ |

**Winner: Pattern 2a** (all checkmarks except "Two tools" tradeoff, which is acceptable).

---

## Consequences

### Positive

- ✅ **GitOps maturity:** Declarative, Git = source of truth, auto-sync, self-heal
- ✅ **Fast addon updates:** <3 min (vs 10-15 min Terraform pipeline)
- ✅ **Self-healing:** ArgoCD restores deleted addons automatically
- ✅ **Multi-environment:** Kustomize overlays = DRY, consistent structure
- ✅ **Audit trail:** ArgoCD tracks every sync (Git commit, user, timestamp)
- ✅ **Platform/tenant isolation:** ArgoCD in `argocd` namespace (RBAC-protected), tenant apps in team namespaces
- ✅ **App-of-apps:** Manage 20+ addons as single root Application

### Negative

- ❌ **Two tools:** Must learn Terraform (AWS) + ArgoCD (K8s)
- ❌ **Bootstrap complexity:** Terraform installs ArgoCD first (chicken-and-egg), then ArgoCD takes over
- ❌ **Drift between tools:** Terraform state (AWS) + Git (K8s addons) = two sources of truth

### Mitigations

- **Two tools:** Acceptable tradeoff — Terraform (AWS infra) + ArgoCD (K8s) = industry standard separation of concerns
- **Bootstrap:** Terraform module handles ArgoCD installation (one-time setup), document in runbook
- **Drift:** Clear boundary = no overlap (Terraform stops at EKS API, ArgoCD starts inside cluster)

---

## Implementation Details

### Bootstrap Flow

**Step 1: Terraform provisions AWS + installs ArgoCD**

```hcl
# Terraform: Create EKS cluster
resource "aws_eks_cluster" "main" {
  name = "financial-services-eks-platform"
  # ... EKS config
}

# Terraform: Install ArgoCD via Helm provider (one-time bootstrap)
resource "helm_release" "argocd" {
  name       = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = "7.7.11"  # ArgoCD v3.4.3
  namespace  = "argocd"
  create_namespace = true

  values = [file("argocd-values.yaml")]

  depends_on = [aws_eks_cluster.main]
}
```

**Step 2: ArgoCD root app (app-of-apps)**

```yaml
# Git: argocd/platform-bootstrap.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: platform-bootstrap
  namespace: argocd
spec:
  project: platform
  source:
    repoURL: https://gitlab.example.com/platform/eks-addons.git
    targetRevision: main
    path: addons/overlays/prod
  destination:
    server: https://kubernetes.default.svc
    namespace: argocd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

**Step 3: Sub-apps (managed by root app)**

```yaml
# Git: addons/base/karpenter.yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: karpenter
  namespace: argocd
spec:
  project: platform
  source:
    repoURL: oci://public.ecr.aws/karpenter/karpenter
    chart: karpenter
    targetRevision: 1.12.0
  destination:
    server: https://kubernetes.default.svc
    namespace: karpenter
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
    - CreateNamespace=true
```

### Dependency Ordering

**Critical:** Some addons depend on others (e.g., Karpenter needs VPC CNI, LBC needs cert-manager). Use **ArgoCD sync waves** to enforce order:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: vpc-cni
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "0"  # First wave
---
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: karpenter
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "1"  # Second wave (depends on VPC CNI)
---
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: aws-load-balancer-controller
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: "2"  # Third wave
```

### GitOps Workflow

**Developer changes addon version:**
1. Update `karpenter.yaml` in Git: `targetRevision: 1.12.0` → `1.12.1`
2. Create PR, CI runs Helm diff (shows what will change)
3. Platform team approves PR
4. Merge to `main` → ArgoCD syncs within 3 min
5. ArgoCD UI shows sync status, Helm release upgraded
6. If sync fails, ArgoCD shows error (e.g., CRD missing), rollback is one button click

**Incident: Karpenter accidentally deleted**

1. Human error: `kubectl delete deployment -n karpenter karpenter`
2. ArgoCD detects drift (<3 min)
3. ArgoCD self-heals: Re-creates Karpenter deployment
4. Audit log: ArgoCD recorded deletion + restore (Git commit SHA, timestamp)

---

## Comparison: Terraform vs ArgoCD for Addon Updates

**Scenario:** Update Kyverno from 1.18.0 → 1.18.1 (security patch)

| Step | Pattern 1 (Terraform) | Pattern 2a (ArgoCD + TF) |
|------|----------------------|-------------------------|
| **1. Change version** | Edit `main.tf`, update Helm chart version | Edit `kyverno.yaml` in Git, update `targetRevision` |
| **2. CI/CD** | Terraform plan runs (10-15 min pipeline) | Helm diff in PR (2 min) |
| **3. Approval** | Review Terraform plan output | Review PR diff |
| **4. Apply** | `terraform apply` (5-10 min) | Merge PR → ArgoCD auto-sync (3 min) |
| **5. Verification** | Manual `kubectl get pods` | ArgoCD UI shows sync status, health checks |
| **6. Rollback (if broken)** | `terraform apply` with old version | ArgoCD rollback button (1 click) |
| **Total time** | **20-30 min** | **<10 min** |

**Verdict:** ArgoCD is **2-3x faster** for addon updates (critical for security patches).

---

## Monitoring & Alerts

| Metric | Alert Threshold | Action |
|--------|----------------|--------|
| **ArgoCD sync failures** | >3 consecutive failures | Page on-call (investigate Helm chart issues, K8s API throttling) |
| **ArgoCD out-of-sync** | >10 min | Check Git repo connectivity, ArgoCD controller health |
| **Addon health** | Any addon pod CrashLoopBackOff >5 min | Page on-call (version incompatibility, config error) |
| **Karpenter missing** | Karpenter deployment not running >2 min | Critical alert (cluster cannot scale) |

---

## Research Sources

- [ArgoCD Documentation](https://argo-cd.readthedocs.io/en/v3.4.3/)
- [EKS Best Practices: GitOps](https://aws.github.io/aws-eks-best-practices/gitops/)
- [ACK Documentation](https://aws-controllers-k8s.github.io/community/)
- [Terraform Helm Provider](https://registry.terraform.io/providers/hashicorp/helm/latest/docs)
- [ArgoCD App-of-Apps Pattern](https://argo-cd.readthedocs.io/en/stable/operator-manual/cluster-bootstrapping/)

---

## Related ADRs

- ADR-001: Deployment Model (EKS Standard enables full addon control)
- ADR-002: Compute Strategy (Karpenter managed by ArgoCD)
- ADR-005: Security Posture (Kyverno, ESO managed by ArgoCD)
- ADR-006: Observability Stack (Prometheus, Datadog managed by ArgoCD)

---

**Status:** ✅ Accepted  
**Last Updated:** 2026-06-08
