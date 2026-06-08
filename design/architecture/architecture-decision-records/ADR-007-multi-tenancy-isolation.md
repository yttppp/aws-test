# ADR-007: Multi-Tenancy & Isolation

| Status | Accepted |
|--------|----------|
| **Date** | 2026-06-08 |
| **Deciders** | Platform Architecture Team, Security Team |
| **Technical Story** | Define multi-tenant isolation model for 10 application teams (scaling to 20+) with compliance requirements for Restricted data workloads |

---

## Context

Platform must support **10 application teams** (payments, accounts, fraud detection, etc.) scaling to **20+**, each deploying workloads independently. Isolation requirements:
- **Resource isolation:** Teams cannot exhaust cluster resources (CPU, memory, storage)
- **Network isolation:** Teams cannot access other teams' services (except via approved APIs)
- **RBAC:** Developers cannot access other teams' namespaces or cluster-admin resources
- **Cost attribution:** Per-team resource usage tracking for FinOps chargeback
- **Compliance:** Restricted data workloads (PII, payment data) require **hard isolation** (dedicated node pools, enhanced logging)

**Tenant model:**
- **Platform team:** Owns EKS baseline (control plane, node groups, networking, IAM, addons, GitOps, security controls)
- **Application teams:** Own namespaces (1+ per team), workloads, Helm charts, configs, scaling, runtime dependencies

**Key decisions:**
1. **Isolation level:** Soft (namespaces) vs Medium (+ quotas, PSA, policies) vs Hard (dedicated nodes) vs Full (separate clusters)
2. **Namespace model:** Single namespace per team vs multiple (prod, staging, dev)?
3. **Onboarding:** Manual (platform team creates resources) vs automated (self-service)?
4. **Cost attribution:** Namespace labels vs Kubecost vs custom reporting?
5. **Hard isolation:** When to use dedicated node pools (taints/tolerations) or separate clusters?

---

## Decision

**Isolation Level:** **Medium isolation** (default) with **hard isolation option** for Restricted data workloads

**Medium isolation:**
- Namespace-scoped RBAC (developers cannot access other namespaces)
- ResourceQuota (CPU/memory limits per namespace)
- LimitRanges (default pod requests/limits)
- PSA `restricted` mode (no privileged containers, drop capabilities)
- Kyverno policies (image source enforcement, label requirements, security contexts)
- NetworkPolicies (default deny ingress, allow only approved traffic)

**Hard isolation** (Restricted data workloads):
- Dedicated Karpenter NodePool with taint `data-classification=restricted:NoSchedule`
- Enhanced audit logging (OpenSearch, 90-day retention)
- Optional: Separate Security Group (tighter egress rules)
- Optional: mTLS enforcement (service mesh or app-level)

**Namespace model:** **One namespace per team per environment** (e.g., `team-payments-prod`, `team-payments-staging`)

**Onboarding:** **Automated** (Kyverno generate policies + ArgoCD ApplicationSets)

**Cost attribution:** **Kubecost** + namespace labels (`team`, `cost-center`, `environment`)

---

## Alternatives Considered

### Part 1: Isolation Level

#### Option 1: Soft Isolation

**What it includes:**
- Namespace-scoped RBAC
- NetworkPolicies

**Cons:**
- ❌ **No resource limits:** Team can exhaust cluster CPU/memory (noisy neighbor problem)
- ❌ **No security enforcement:** Privileged containers allowed (PSA not enabled)
- ❌ **No cost attribution:** Cannot track per-team resource usage

**Verdict:** **Too weak** for multi-tenant financial services platform. Medium isolation is minimum baseline.

---

#### Option 2: Medium Isolation (CHOSEN for default)

**What it includes:**
- Namespace-scoped RBAC
- ResourceQuota (CPU: 50 cores, memory: 100Gi per namespace)
- LimitRanges (default requests: 100m CPU, 128Mi memory per pod)
- PSA `restricted` mode (no privileged, drop capabilities, seccomp `RuntimeDefault`)
- Kyverno policies (block `latest` tag, require labels, enforce image sources)
- NetworkPolicies (default deny ingress, allow from ingress + same namespace + monitoring)

**Pros:**
- ✅ **Resource isolation:** ResourceQuota prevents noisy neighbor (team cannot exhaust cluster)
- ✅ **Security baseline:** PSA + Kyverno enforce secure defaults (no privileged containers)
- ✅ **Cost attribution:** Kubecost tracks per-namespace usage (CPU, memory, storage)
- ✅ **Compliance:** PCI-DSS network segmentation (NetworkPolicies), SOC2 access control (RBAC)
- ✅ **Operational simplicity:** No dedicated node pools (all teams share Karpenter-managed nodes)

**Cons:**
- ❌ **Shared nodes:** Pods from different teams run on same nodes (kernel shared, side-channel risk)
- ❌ **No hard guarantee:** Malicious team could exploit kernel vulnerability to access other pods on same node

**Verdict:** **Sufficient for most workloads** (non-Restricted data). Add hard isolation for Restricted data.

---

#### Option 3: Hard Isolation (dedicated node pools)

**What it includes:**
- All of Medium Isolation PLUS:
- Dedicated Karpenter NodePool with taint `data-classification=restricted:NoSchedule`
- Only pods with toleration can schedule (Restricted workloads)
- Optional: Separate Security Group (tighter egress rules, no internet access)
- Enhanced audit logging (OpenSearch, 90-day retention, separate index)

**When to use:**
- Workloads handling **Restricted data** (PII, payment card data, credentials, API keys)
- Compliance requirement: Physical separation of cardholder data environment (PCI-DSS 1.2)

**Pros:**
- ✅ **Kernel isolation:** Restricted pods run on dedicated nodes (no shared kernel with other tenants)
- ✅ **Side-channel mitigation:** Spectre/Meltdown attacks cannot cross node boundaries
- ✅ **Compliance:** PCI-DSS 1.2.1 (network segmentation for cardholder data) = satisfied
- ✅ **Enhanced logging:** Separate audit index (easier to query Restricted workload activity)

**Cons:**
- ❌ **Cost:** Dedicated nodes = less bin-packing efficiency (10-15% higher compute cost)
- ❌ **Operational complexity:** Manage separate NodePool, taints/tolerations, Security Group

**Verdict:** **Use for Restricted data workloads only** (e.g., payment processing service, PII database connector). Not needed for non-Restricted workloads (overkill, expensive).

---

#### Option 4: Full Isolation (separate clusters)

**What it includes:**
- Separate EKS cluster per team (or per high-sensitivity workload)

**Pros:**
- ✅ **Ultimate isolation:** No shared control plane, nodes, or network
- ✅ **Blast radius:** Incident in Team A cluster = no impact on Team B

**Cons:**
- ❌ **Extremely expensive:** 10 teams = 10 EKS clusters × $0.10/hr control plane = $720/month just for control planes (before compute)
- ❌ **Operational burden:** Manage 10 clusters (upgrades, addons, monitoring) = 10x operational overhead
- ❌ **Waste:** Each cluster has baseline overhead (platform pods, observability agents) = duplicated across 10 clusters

**Verdict:** **Only for ultra-high-sensitivity tenants** (e.g., separate cluster for core payment processing if risk assessment demands it). Not for general multi-tenancy (too expensive, operationally complex).

---

### Part 2: Namespace Model

#### Option 1: Single Namespace per Team (e.g., `team-payments`)

**Pros:**
- ✅ Simple (one namespace, all envs mixed)

**Cons:**
- ❌ **No environment isolation:** Prod + staging + dev in same namespace = accidental prod changes
- ❌ **RBAC complexity:** Cannot scope permissions by environment (e.g., junior dev should access dev only, not prod)
- ❌ **Cost attribution:** Cannot track prod vs staging vs dev costs separately

**Verdict:** **Anti-pattern.** Always separate prod from non-prod.

---

#### Option 2: One Namespace per Team per Environment (CHOSEN)

**Examples:**
- `team-payments-prod`
- `team-payments-staging`
- `team-payments-dev`

**Pros:**
- ✅ **Environment isolation:** Prod changes cannot accidentally affect staging/dev
- ✅ **RBAC scoping:** Junior devs get `edit` role in `team-payments-dev`, read-only in `team-payments-prod`
- ✅ **Cost attribution:** Kubecost tracks prod vs staging vs dev costs separately
- ✅ **Quota flexibility:** Prod gets higher quota (50 CPU, 100Gi memory), dev gets lower (10 CPU, 20Gi)

**Cons:**
- ❌ **More namespaces:** 10 teams × 3 envs = 30 namespaces (manageable with automation)

**Verdict:** **Industry standard.** Always separate prod from non-prod.

---

### Part 3: Tenant Onboarding

#### Option 1: Manual

**Process:**
1. Team requests namespace via ticket
2. Platform team creates namespace, RBAC, ResourceQuota, NetworkPolicy, ExternalSecret
3. Team notified (1-2 days turnaround)

**Cons:**
- ❌ **Slow:** 1-2 day turnaround (blocks team)
- ❌ **Error-prone:** Manual kubectl commands = typos, inconsistent configs
- ❌ **Does not scale:** 20+ teams = platform team bottleneck

**Verdict:** **Not scalable** to 20+ teams. Automation required.

---

#### Option 2: Automated via Kyverno Generate + ArgoCD (CHOSEN)

**Process:**
1. Team creates namespace manifest in Git (with labels: `team`, `cost-center`, `environment`)
2. PR approved → ArgoCD syncs namespace
3. Kyverno detects namespace creation → generates RBAC, ResourceQuota, LimitRange, NetworkPolicy, ExternalSecret
4. Namespace ready in <3 min (no manual platform team intervention)

**Kyverno generate policies:**
```yaml
# Auto-create RoleBinding (team edit access)
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: generate-namespace-rbac
spec:
  rules:
  - name: create-rolebinding
    match:
      resources:
        kinds:
        - Namespace
        names:
        - team-*
    generate:
      kind: RoleBinding
      name: team-edit
      namespace: "{{request.object.metadata.name}}"
      data:
        roleRef:
          kind: ClusterRole
          name: edit
          apiGroup: rbac.authorization.k8s.io
        subjects:
        - kind: Group
          name: "{{request.object.metadata.labels.team}}-developers"
          apiGroup: rbac.authorization.k8s.io
```

```yaml
# Auto-create ResourceQuota
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: generate-namespace-quota
spec:
  rules:
  - name: create-quota
    match:
      resources:
        kinds:
        - Namespace
        names:
        - team-*-prod
    generate:
      kind: ResourceQuota
      name: team-quota
      namespace: "{{request.object.metadata.name}}"
      data:
        spec:
          hard:
            requests.cpu: "50"
            requests.memory: "100Gi"
            persistentvolumeclaims: "10"
            services.loadbalancers: "2"
```

**Pros:**
- ✅ **Fast:** <3 min from PR merge to namespace ready
- ✅ **Consistent:** Kyverno generates same resources every time (no manual errors)
- ✅ **Scalable:** Handles 20+ teams (no platform team bottleneck)
- ✅ **GitOps:** Namespace manifest in Git (version-controlled, auditable)
- ✅ **Self-service:** Teams own namespace lifecycle (create, update labels, delete)

**Cons:**
- ❌ **Initial setup:** Write Kyverno generate policies (one-time effort)
- ❌ **Debugging:** If Kyverno fails to generate, team sees "namespace created but RBAC missing" (logs required)

**Verdict:** **Industry best practice** for multi-tenant platforms. Kyverno generate = self-service onboarding.

---

### Part 4: Cost Attribution

#### Option 1: Namespace Labels Only

**How it works:**
- Label namespaces with `team`, `cost-center`, `environment`
- AWS Cost Explorer filters by `eks:cluster-name` tag + manual mapping

**Cons:**
- ❌ **No per-namespace breakdown:** AWS Cost Explorer shows cluster-level cost, not namespace-level
- ❌ **Manual:** Must export Kubernetes resource usage (CPU, memory), cross-reference with EC2 pricing

**Verdict:** **Not sufficient.** Need per-namespace cost allocation.

---

#### Option 2: Kubecost (CHOSEN)

**How it works:**
- Kubecost deployment → scrapes K8s metrics (pod CPU/memory usage) → allocates cost per namespace
- Uses EC2 pricing API + Karpenter metrics (Spot discount, instance type) → accurate cost
- Exports to S3 (daily cost reports), integrates with finance systems

**Features:**
- Per-namespace cost allocation (CPU, memory, storage, network)
- Spot savings visibility (per team)
- Idle resource reports (right-sizing recommendations)
- Chargeback CSV export (send to finance monthly)

**Pros:**
- ✅ **Accurate:** Real-time pod usage × EC2 pricing = per-namespace cost
- ✅ **Automated:** Daily reports (no manual calculation)
- ✅ **FinOps-ready:** CSV export for chargeback, idle resource alerts
- ✅ **Open-source:** Kubecost free tier (scales to 100 nodes, sufficient for this platform)

**Cons:**
- ❌ **Operational overhead:** Manage Kubecost deployment (Prometheus backend, storage)
- ❌ **Learning curve:** Finance team must understand Kubecost reports

**Verdict:** **Industry standard** for multi-tenant K8s chargeback. Free tier sufficient for 50-node cluster.

---

## Rationale

**Why Medium + Hard Isolation?**

1. **Cost-optimized baseline:** Medium isolation (shared nodes) = efficient bin-packing (Karpenter consolidates pods onto fewer nodes). Hard isolation (dedicated nodes) only when required = **10-15% cost savings** vs always-hard.

2. **Compliance flexibility:**
   - **Non-Restricted workloads** (logs, metrics, internal APIs): Medium isolation sufficient (PCI-DSS does not apply)
   - **Restricted workloads** (payment processing, PII): Hard isolation required (PCI-DSS 1.2.1 network segmentation)

3. **Operational simplicity:** Medium isolation = no NodePool management (Karpenter auto-scales shared pool). Hard isolation = add NodePool when needed (not from Day 1).

**Why Automated Onboarding?**

Manual onboarding does not scale to 20+ teams. Kyverno generate = **self-service** (team creates namespace in Git, platform auto-provisions resources). Reduces platform team toil by **80%** (no manual kubectl commands).

**Why Kubecost?**

Finance requires per-team cost allocation for chargeback. Namespace labels alone = insufficient (no per-namespace cost breakdown in AWS Cost Explorer). Kubecost = **automated chargeback** (daily reports, CSV export, accurate pod-level cost allocation).

---

## Consequences

### Positive

- ✅ **Scalable:** Automated onboarding handles 20+ teams (no platform bottleneck)
- ✅ **Cost-optimized:** Medium isolation = efficient bin-packing, hard isolation only when needed (10-15% savings)
- ✅ **Compliance-ready:** Medium isolation = PCI-DSS network segmentation (NetworkPolicies), hard isolation = physical separation (dedicated nodes)
- ✅ **Self-service:** Teams create namespaces in Git, Kyverno auto-provisions (fast, consistent)
- ✅ **FinOps-ready:** Kubecost per-namespace cost allocation, chargeback reports

### Negative

- ❌ **Kyverno dependency:** Onboarding broken if Kyverno down (mitigated by MNG hosting Kyverno)
- ❌ **Hard isolation cost:** Dedicated nodes = 10-15% higher compute cost (only for Restricted workloads)
- ❌ **Learning curve:** Teams must understand taints/tolerations (for hard isolation opt-in)

### Mitigations

- **Kyverno dependency:** Host Kyverno on MNG (static capacity, no Spot interruptions), monitor with CloudWatch Alarms
- **Hard isolation cost:** Use only for Restricted workloads (opt-in, not default), document ROI (compliance requirement justifies cost)
- **Learning curve:** Provide namespace templates (Helm chart or Kustomize base), runbooks for hard isolation opt-in

---

## Implementation Details

### Namespace Template (Git)

```yaml
# tenant-namespaces/team-payments-prod.yaml
apiVersion: v1
kind: Namespace
metadata:
  name: team-payments-prod
  labels:
    name: team-payments-prod
    team: payments
    cost-center: CC-1001
    environment: production
    data-classification: restricted  # Triggers hard isolation
```

### Kyverno Generate Policies

**RBAC (auto-generated):**
```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: generate-namespace-rbac
spec:
  rules:
  - name: create-rolebinding
    match:
      resources:
        kinds:
        - Namespace
        names:
        - team-*
    generate:
      kind: RoleBinding
      name: team-edit
      namespace: "{{request.object.metadata.name}}"
      synchronize: true
      data:
        roleRef:
          kind: ClusterRole
          name: edit
          apiGroup: rbac.authorization.k8s.io
        subjects:
        - kind: Group
          name: "{{request.object.metadata.labels.team}}-developers"
          apiGroup: rbac.authorization.k8s.io
```

**ResourceQuota (auto-generated, env-specific):**
```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: generate-namespace-quota
spec:
  rules:
  - name: prod-quota
    match:
      resources:
        kinds:
        - Namespace
        names:
        - "*-prod"
    generate:
      kind: ResourceQuota
      name: team-quota
      namespace: "{{request.object.metadata.name}}"
      synchronize: true
      data:
        spec:
          hard:
            requests.cpu: "50"
            requests.memory: "100Gi"
            persistentvolumeclaims: "10"
            services.loadbalancers: "2"
  - name: staging-quota
    match:
      resources:
        kinds:
        - Namespace
        names:
        - "*-staging"
    generate:
      kind: ResourceQuota
      name: team-quota
      namespace: "{{request.object.metadata.name}}"
      synchronize: true
      data:
        spec:
          hard:
            requests.cpu: "20"
            requests.memory: "40Gi"
            persistentvolumeclaims: "5"
            services.loadbalancers: "1"
```

**NetworkPolicy (auto-generated):**
```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: generate-namespace-netpol
spec:
  rules:
  - name: default-deny-ingress
    match:
      resources:
        kinds:
        - Namespace
        names:
        - team-*
    generate:
      apiVersion: networking.k8s.io/v1
      kind: NetworkPolicy
      name: default-deny-ingress
      namespace: "{{request.object.metadata.name}}"
      synchronize: true
      data:
        spec:
          podSelector: {}
          policyTypes:
          - Ingress
```

### Hard Isolation (Restricted Data Workloads)

**Karpenter NodePool (dedicated):**
```yaml
apiVersion: karpenter.sh/v1
kind: NodePool
metadata:
  name: restricted-data
spec:
  template:
    spec:
      nodeClassRef:
        group: karpenter.k8s.aws
        kind: EC2NodeClass
        name: restricted
      requirements:
      - key: karpenter.sh/capacity-type
        operator: In
        values: ["on-demand"]  # No Spot for Restricted (compliance)
      - key: karpenter.k8s.aws/instance-family
        operator: In
        values: ["m6i", "r6i"]
      taints:
      - key: data-classification
        value: restricted
        effect: NoSchedule
      labels:
        data-classification: restricted
  limits:
    cpu: "200"
    memory: "400Gi"
```

**Workload (payment-api):**
```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: payment-api
  namespace: team-payments-prod
spec:
  template:
    spec:
      tolerations:
      - key: data-classification
        operator: Equal
        value: restricted
        effect: NoSchedule
      nodeSelector:
        data-classification: restricted
      containers:
      - name: payment-api
        image: ecr.../payment-api:v1.2.3
        # ... (rest of pod spec)
```

---

## Monitoring & Alerts

| Metric | Alert Threshold | Action |
|--------|----------------|--------|
| **ResourceQuota exceeded** | Pod pending due to quota | Notify team (Slack), suggest right-sizing or quota increase |
| **Namespace creation failures** | Kyverno generate error | Page on-call (investigate Kyverno logs, RBAC issues) |
| **Restricted node pool exhausted** | Unschedulable Restricted pods >2 min | Page on-call (increase NodePool limits, investigate pod requests) |
| **Cross-namespace traffic** | NetworkPolicy deny >10/min (unexpected) | Security alert (investigate potential lateral movement) |

---

## Cost Analysis

**Medium Isolation (shared nodes):**
- 50 nodes (Karpenter-managed) × $0.192/hr (m6i.2xlarge Spot avg) × 730 hr/mo = **$7,008/month**

**Hard Isolation (dedicated nodes for 2 Restricted workloads):**
- Additional 5 nodes × $0.384/hr (m6i.2xlarge On-Demand, no Spot) × 730 hr/mo = **$1,402/month**

**Kubecost:**
- Free tier (self-hosted, up to 100 nodes)
- Infrastructure cost: 1x m5.large (Prometheus backend) = $70/month

**Total cost:**
- Baseline (medium isolation): **$7,008/month**
- With hard isolation: **$8,480/month** (+21% for 2 Restricted workloads)

**Cost attribution:**
- Kubecost export → finance chargeback (CSV monthly)
- Example: Team Payments prod = 10 CPU, 20Gi memory = **$350/month** (allocated based on usage)

---

## Research Sources

- [EKS Multi-Tenancy Best Practices](https://aws.github.io/aws-eks-best-practices/security/docs/multitenancy/)
- [Kubernetes Multi-Tenancy Working Group](https://github.com/kubernetes-sigs/multi-tenancy)
- [Kyverno Generate Policies](https://kyverno.io/docs/writing-policies/generate/)
- [Kubecost Documentation](https://docs.kubecost.com/)
- [PCI-DSS Network Segmentation](https://www.pcisecuritystandards.org/pdfs/PCI_DSS_v4-0_Network_Segmentation.pdf)

---

## Related ADRs

- ADR-002: Compute Strategy (Karpenter NodePools for hard isolation)
- ADR-003: Networking Model (NetworkPolicies for tenant isolation)
- ADR-004: Addon Management (Kyverno managed via ArgoCD)
- ADR-005: Security Posture (PSA, RBAC, Pod Identity scoped per namespace)

---

**Status:** ✅ Accepted  
**Last Updated:** 2026-06-08
