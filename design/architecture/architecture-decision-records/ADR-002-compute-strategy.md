# ADR-002: Compute Strategy

| Status | Accepted |
|--------|----------|
| **Date** | 2026-06-08 |
| **Deciders** | Platform Architecture Team, FinOps |
| **Technical Story** | Select compute autoscaling strategy for dynamic workload scaling and cost optimization |

---

## Context

With EKS Standard selected (ADR-001), we must choose a compute autoscaling strategy for 500-1000 pods with spiky traffic patterns (payday, payment events, campaigns). The platform must:
- Scale rapidly during traffic spikes (<60s node provisioning)
- Optimize costs during off-peak (consolidation, Spot utilization)
- Support mixed workload types (sync APIs, async workers, CronJobs, platform services)
- Enable future Graviton (ARM) migration for cost savings

**Options:**
1. **Karpenter:** Dynamic, bin-packing, fast provisioning, native Spot support
2. **Managed Node Groups (MNG):** ASG-based, predictable, AWS-managed lifecycle
3. **Cluster Autoscaler (CA):** Legacy ASG-based autoscaling (pre-Karpenter)
4. **EKS Auto Mode compute:** AWS-managed (ruled out in ADR-001)
5. **Hybrid:** Karpenter for app workloads + MNG for platform services

---

## Decision

**We will use Karpenter v1.12 as the primary compute strategy**, with an **optional Managed Node Group (MNG)** for platform-critical services (ArgoCD, Karpenter itself, observability agents).

**Hybrid configuration:**
- **Karpenter:** 90% of compute capacity (application workloads, dynamic scaling)
- **MNG (optional):** 10% of capacity (platform services, static 3-node baseline)

---

## Alternatives Considered

### Option 1: Karpenter (PRIMARY CHOICE)

**How it works:**
- Watches for **unschedulable pods** → provisions EC2 instances matching pod requirements
- **Bin-packing:** Consolidates pods onto fewer nodes during scale-down
- **Native Spot support:** Handles interruptions gracefully, diversifies across instance types
- **Fast provisioning:** <60s from pod pending → node ready (vs ASG ~3-5 min)
- **Drift:** Automatically refreshes nodes based on expiration (7-day default) or NodePool changes

**Pros:**
- ✅ **Cost optimization:** 20-30% savings via consolidation + Spot (vs pure On-Demand MNG)
- ✅ **Speed:** Provisions nodes in <60s (critical for spiky traffic)
- ✅ **Flexibility:** Right-sizes instances to pod requests (no wasted capacity)
- ✅ **Spot native:** `price-capacity-optimized` strategy, graceful interruption handling
- ✅ **Mixed architecture:** Easy x86 + Graviton (ARM) node pools with instance type selection
- ✅ **Maintenance:** Automatic node refresh via drift (no manual AMI updates)
- ✅ **Multi-tenancy:** Supports dedicated NodePools with taints for Restricted data workloads

**Cons:**
- ❌ **Operational complexity:** Requires NodePool configuration, understanding of instance types
- ❌ **Karpenter self-hosting risk:** If Karpenter crashes, cannot scale (mitigated by MNG for Karpenter pod)
- ❌ **Learning curve:** Team must understand Karpenter vs traditional ASG model

**Fit for requirements:**
- **Cost:** ✅ Best-in-class (consolidation + Spot)
- **Scale:** ✅ Handles 500-1000 pods, scales to 2000+ easily
- **Speed:** ✅ <60s node provisioning
- **Spiky traffic:** ✅ Rapid scale-up, aggressive scale-down
- **Graviton roadmap:** ✅ Easy to add ARM instance types

---

### Option 2: Managed Node Groups (MNG)

**How it works:**
- **AWS-managed ASG:** EKS controls launch template, node lifecycle
- **Rolling updates:** Automatic node refresh during EKS upgrades
- **Predictable:** Fixed instance types, capacity reservations

**Pros:**
- ✅ **Predictable:** Fixed capacity, easy to reason about
- ✅ **Simple:** Familiar ASG model, less operational complexity
- ✅ **AWS-managed lifecycle:** Automatic node refresh during EKS upgrades
- ✅ **Spot support:** Can mix On-Demand + Spot in MNG (though less sophisticated than Karpenter)

**Cons:**
- ❌ **Slower scaling:** ASG takes 3-5 min to provision nodes (vs Karpenter <60s)
- ❌ **No bin-packing:** Cluster Autoscaler (required for MNG autoscaling) is less efficient than Karpenter
- ❌ **Cost:** No consolidation optimization (wastes ~15-20% capacity vs Karpenter)
- ❌ **Rigidity:** Fixed instance types per ASG (need multiple ASGs for mixed instance families)
- ❌ **Graviton migration:** Requires separate ASG for ARM instances (operational overhead)

**Fit for requirements:**
- **Cost:** ⚠️ Acceptable but not optimized
- **Scale:** ✅ Supports 1000+ pods (via Cluster Autoscaler)
- **Speed:** ❌ 3-5 min provisioning (slow for spiky traffic)
- **Spiky traffic:** ⚠️ Workable but slower response
- **Graviton roadmap:** ⚠️ Requires separate ASG (more complex)

**Verdict:** Use MNG only for **platform-critical services** (static capacity, no aggressive scaling).

---

### Option 3: Cluster Autoscaler (CA)

**How it works:**
- Legacy autoscaling solution (pre-Karpenter)
- Monitors unschedulable pods → scales ASGs

**Pros:**
- ✅ Battle-tested (existed before Karpenter)
- ✅ Works with MNG

**Cons:**
- ❌ **Deprecated by Karpenter:** AWS recommends Karpenter for new clusters
- ❌ **Slower than Karpenter:** ASG-based scaling (3-5 min)
- ❌ **No bin-packing:** Scales up nodes but doesn't consolidate efficiently
- ❌ **Configuration complexity:** One CA per ASG (multi-ASG management is painful)

**Verdict:** **Do not use.** Karpenter is the successor and objectively better for new EKS clusters.

---

### Option 4: EKS Auto Mode Compute

**Ruled out in ADR-001** (limited control, compliance risks).

---

### Option 5: Hybrid (Karpenter + MNG) — CHOSEN

**Why hybrid?**

**Problem:** Karpenter itself runs as a pod on EKS nodes. If all nodes are Karpenter-managed and Karpenter crashes (bug, misconfiguration, AWS API throttling), the cluster **cannot scale** (no nodes to schedule Karpenter pod).

**Solution:** Run Karpenter on a **small, static MNG** (3 nodes, one per AZ). This MNG also hosts other platform-critical services:
- ArgoCD (GitOps engine — if down, no deployments)
- Observability agents (Prometheus, Datadog Agent — if down, no monitoring)
- Kyverno (policy engine — if down, no admission control)

**MNG configuration:**
- **Instance type:** m6i.large (2 vCPU, 8 GiB RAM, cheap, sufficient for platform pods)
- **Capacity:** 3 nodes (one per AZ, static, no autoscaling)
- **Purchase option:** On-Demand only (platform services are critical, no Spot interruptions)
- **Taint:** `node-role.kubernetes.io/platform:NoSchedule` (only platform pods tolerate)
- **Update strategy:** Rolling update, max unavailable: 1 (during EKS upgrades)

**Cost impact:**
- 3x m6i.large On-Demand = ~$0.192/hr × 3 × 730 hr/mo = **$420/month** (fixed baseline)
- Total cluster cost (500-1000 pods): ~$5,000-$10,000/month (Karpenter-managed)
- MNG overhead: **~5-8% of total compute cost** (acceptable for stability)

**Verdict:** Hybrid gives **best of both worlds** — Karpenter cost optimization + MNG stability.

---

## Rationale

**Why Karpenter wins for application workloads:**

1. **Cost optimization is critical:** At 500-1000 pods with spiky traffic, Karpenter's consolidation + Spot strategy saves **$1,000-$3,000/month** vs MNG-only approach. For a financial services platform under FinOps scrutiny, this is non-negotiable.

2. **Speed matters for spiky traffic:** Payment events, payday spikes, merchant campaigns can 2-3x traffic in minutes. Karpenter's <60s provisioning (vs MNG 3-5 min) means **fewer user-facing errors during scale-up**.

3. **Right-sizing prevents waste:** Karpenter bins packs pods based on actual resource requests. MNG with Cluster Autoscaler over-provisions by ~15-20% (entire ASG min size even if 1 pod needs capacity).

4. **Graviton roadmap:** Future ARM migration for cost savings (20-30% cheaper than x86) is **trivial with Karpenter** (add arm64 instance types to NodePool) vs MNG (create separate ASG, manage mixed fleet).

5. **Multi-tenancy future-proofing:** If we need hard isolation (dedicated node pools for Restricted data), Karpenter supports **multiple NodePools with taints** easily. MNG requires multiple ASGs with complex lifecycle management.

**Why MNG for platform services:**

1. **Karpenter self-hosting risk:** Running Karpenter on Karpenter-managed nodes = circular dependency. If Karpenter crashes and nodes expire, cluster is **unable to self-heal**. MNG breaks this cycle.

2. **Platform service criticality:** ArgoCD down = no deployments. Observability down = no incident detection. These services must **never be evicted**. Spot nodes (Karpenter default) have interruption risk. MNG On-Demand = guaranteed uptime.

3. **Simplicity for static workloads:** Platform services are **static capacity** (3-5 replicas, no autoscaling). MNG's predictability is an advantage here (no need for Karpenter's dynamic provisioning).

---

## Consequences

### Positive

- ✅ **Cost savings:** 20-30% reduction vs MNG-only (Karpenter consolidation + Spot)
- ✅ **Fast scaling:** <60s node provisioning (vs 3-5 min with ASG)
- ✅ **Right-sizing:** No wasted capacity (Karpenter bin-packing)
- ✅ **Spot native:** Graceful interruption handling, diversified instance types
- ✅ **Graviton-ready:** Easy ARM migration (just add instance types)
- ✅ **Multi-tenancy:** Flexible NodePools for hard isolation (future)
- ✅ **Platform stability:** MNG ensures Karpenter/ArgoCD always running

### Negative

- ❌ **Operational complexity:** Team must learn Karpenter (NodePools, interruption handling, consolidation tuning)
- ❌ **Dual management:** Maintain both Karpenter NodePools + MNG (though MNG is static, low overhead)
- ❌ **Spot interruption handling:** Applications must tolerate graceful shutdowns (30-120s notice)

### Mitigations

- **Complexity:** Provide runbooks, Terraform modules, default NodePool templates
- **Spot interruptions:** Use PDBs (minAvailable: 2), health probes, graceful shutdown hooks (SIGTERM handling)
- **Monitoring:** Karpenter metrics in Prometheus, CloudWatch Alarms for provisioning failures

---

## Implementation Details

### Karpenter NodePool: General Purpose (x86)

```yaml
apiVersion: karpenter.sh/v1
kind: NodePool
metadata:
  name: general-purpose
spec:
  template:
    spec:
      nodeClassRef:
        group: karpenter.k8s.aws
        kind: EC2NodeClass
        name: default
      requirements:
      - key: karpenter.sh/capacity-type
        operator: In
        values: ["on-demand", "spot"]  # 80% Spot via weight
      - key: kubernetes.io/arch
        operator: In
        values: ["amd64"]
      - key: karpenter.k8s.aws/instance-family
        operator: In
        values: ["m6i", "m6a", "r6i", "r6a", "c6i", "c6a"]
      - key: karpenter.k8s.aws/instance-size
        operator: In
        values: ["xlarge", "2xlarge", "4xlarge"]
  limits:
    cpu: "1000"
    memory: "2000Gi"
  disruption:
    consolidationPolicy: WhenEmptyOrUnderutilized
    consolidateAfter: 30s
    budgets:
    - nodes: "10%"
    expireAfter: 168h  # 7 days — force node refresh
```

### Karpenter NodePool: Graviton Optimized (ARM, future)

```yaml
apiVersion: karpenter.sh/v1
kind: NodePool
metadata:
  name: graviton-optimized
spec:
  template:
    spec:
      nodeClassRef:
        group: karpenter.k8s.aws
        kind: EC2NodeClass
        name: graviton
      requirements:
      - key: kubernetes.io/arch
        operator: In
        values: ["arm64"]
      - key: karpenter.k8s.aws/instance-family
        operator: In
        values: ["m7g", "r7g", "c7g"]
      taints:
      - key: workload
        value: graviton
        effect: NoSchedule
  limits:
    cpu: "500"
    memory: "1000Gi"
  disruption:
    consolidationPolicy: WhenEmptyOrUnderutilized
    consolidateAfter: 30s
    expireAfter: 168h
```

### MNG: Platform Services

```hcl
# Terraform
resource "aws_eks_node_group" "platform" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "platform-services"
  node_role_arn   = aws_iam_role.eks_node_group.arn
  subnet_ids      = aws_subnet.private[*].id

  instance_types = ["m6i.large"]
  capacity_type  = "ON_DEMAND"

  scaling_config {
    desired_size = 3
    max_size     = 3
    min_size     = 3
  }

  update_config {
    max_unavailable = 1
  }

  taint {
    key    = "node-role.kubernetes.io/platform"
    value  = "true"
    effect = "NO_SCHEDULE"
  }

  labels = {
    "node-role.kubernetes.io/platform" = "true"
    "eks.amazonaws.com/compute-type"   = "managed-node-group"
  }
}
```

---

## Cost Analysis

**Scenario: 500 pods steady state, 1000 pods peak**

| Strategy | Steady State | Peak | Monthly Cost | Savings vs MNG-Only |
|----------|-------------|------|--------------|---------------------|
| **Karpenter (80% Spot, 20% On-Demand)** | ~25 nodes | ~50 nodes | **$5,200** | **-28%** |
| **MNG On-Demand only** | ~30 nodes | ~60 nodes | $7,200 | Baseline |
| **MNG (50% Spot)** | ~28 nodes | ~55 nodes | $5,800 | -19% |

**Assumptions:**
- m6i.2xlarge On-Demand: $0.384/hr
- m6i.2xlarge Spot (avg): $0.115/hr (70% discount)
- Average pod resource requests: 250m CPU, 512Mi memory
- Karpenter consolidation: 15% fewer nodes vs Cluster Autoscaler

**MNG baseline cost:** 3x m6i.large On-Demand = $420/month (included in all scenarios)

**Verdict:** Karpenter saves **$2,000/month** vs MNG-only. At scale (1000+ pods), savings increase to **$4,000-$5,000/month**.

---

## Monitoring & Alerts

| Metric | Alert Threshold | Action |
|--------|----------------|--------|
| **Karpenter provisioning failures** | >5/hour | Page on-call (investigate AWS API throttling, subnet capacity) |
| **Spot interruptions** | >10/hour | Review instance type diversification, increase On-Demand ratio |
| **Consolidation duration** | >5 min | Check for PDB blocking, pod anti-affinity issues |
| **Node drift lag** | >12 hours | Investigate why nodes not refreshing (AMI pull failures?) |
| **Unschedulable pods** | >5 for >2 min | Check Karpenter limits (CPU/memory caps), subnet IP exhaustion |

---

## Research Sources

- [Karpenter Documentation](https://karpenter.sh/docs/v1.12/)
- [EKS Best Practices: Karpenter](https://aws.github.io/aws-eks-best-practices/karpenter/)
- [AWS EC2 Spot Best Practices](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/spot-best-practices.html)
- [Karpenter vs Cluster Autoscaler](https://aws.amazon.com/blogs/containers/comparing-karpenter-and-cluster-autoscaler/)
- [EKS Managed Node Groups](https://docs.aws.amazon.com/eks/latest/userguide/managed-node-groups.html)

---

## Related ADRs

- ADR-001: Deployment Model (EKS Standard enables Karpenter)
- ADR-003: Networking Model (Prefix Delegation enables 110 pods/node)
- ADR-007: Multi-Tenancy (NodePools for hard isolation)

---

**Status:** ✅ Accepted  
**Last Updated:** 2026-06-08
