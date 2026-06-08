# ADR-009: Upgrade Strategy

| Status | Accepted |
|--------|----------|
| **Date** | 2026-06-08 |
| **Deciders** | Platform Architecture Team, SRE Team |
| **Technical Story** | Define Kubernetes version upgrade strategy for production EKS cluster with 99.9% availability target and financial services compliance requirements |

---

## Context

EKS cluster requires **regular Kubernetes version upgrades** due to:
- **EKS version lifecycle:** Kubernetes releases 3 minor versions/year (1.36, 1.37, 1.38, etc.)
- **Standard support window:** 14 months per version (free security patches, bug fixes)
- **Extended support window:** +12 months (paid, security patches only, $0.60/cluster/hour = ~$438/month)
- **Auto-upgrade risk:** If not upgraded by end of extended support, AWS auto-upgrades to oldest extended version (loss of control)

**Current version:** EKS 1.36 (released Feb 2026, standard support until Apr 2027)

**Upgrade challenges:**
- **API deprecations:** Each K8s version removes APIs (e.g., 1.29 removed FlowSchema v1beta2)
- **Addon compatibility:** VPC CNI, kube-proxy, CoreDNS, Karpenter, ArgoCD must support new version
- **Workload compatibility:** Applications may break (deprecated API usage, changed behavior)
- **Downtime risk:** Control plane upgrade = 15 min, node refresh = 30-60 min (PDB violations possible)
- **Compliance:** Change management process (SOC2 CC8.1) requires testing, approval, rollback plan

**Key decisions:**
1. **Upgrade approach:** In-place vs Blue-green
2. **Upgrade cadence:** Every release (aggressive) vs every 6-12 months (conservative)
3. **Testing strategy:** Dev → Staging → Prod sequence
4. **Node refresh:** Rolling update (MNG) vs Karpenter drift
5. **Maintenance window:** Scheduled (Sunday 02:00-06:00 SGT) vs anytime
6. **Rollback plan:** How to revert if upgrade breaks critical workload?

---

## Decision

**Upgrade Approach:** **In-place upgrades** (control plane + rolling node refresh)  
**Upgrade Cadence:** **Within 6 months of new K8s version release** (stay in first half of standard support)  
**Testing:** **Dev → Staging → Prod** (1 week between each environment)  
**Node Refresh:** **Karpenter drift** (automatic, graceful) for app workloads, **MNG rolling update** for platform services  
**Maintenance Window:** **Scheduled** (Sunday 02:00-06:00 SGT for production)  
**Rollback:** **Snapshots + tested rollback runbook** (control plane = irreversible, workload rollback via ArgoCD)

---

## Alternatives Considered

### Part 1: Upgrade Approach

#### Option 1: In-Place Upgrade (CHOSEN)

**How it works:**
1. **Control plane upgrade:** EKS upgrades API server, controller-manager, scheduler (AWS-managed, ~15 min, rolling across AZs)
2. **Addon upgrade:** Update EKS-managed addons (VPC CNI, kube-proxy, CoreDNS) — compatibility guaranteed by AWS
3. **Node refresh:** Replace worker nodes with new AMI (supports new kubelet version)
   - **Karpenter:** Set `spec.template.spec.kubelet.kubernetesVersion: 1.37` → Karpenter drifts old nodes, provisions new
   - **MNG:** Rolling update (max unavailable: 1) — EKS drains nodes gracefully
4. **Self-managed addon upgrade:** ArgoCD syncs new Helm chart versions (Karpenter, LBC, ESO, etc.)

**Pros:**
- ✅ **Lowest cost:** Single cluster, no duplicate infrastructure
- ✅ **Simple:** Familiar process (same cluster, just upgrade API version)
- ✅ **AWS-supported:** EKS guarantees in-place upgrade path (no need to manually migrate resources)
- ✅ **Fast:** Control plane ~15 min, nodes ~30-60 min (rolling, respects PDBs)

**Cons:**
- ❌ **Downtime risk:** If upgrade breaks critical addon (e.g., Karpenter), cluster cannot scale until fixed
- ❌ **No instant rollback:** Control plane upgrade is **irreversible** (cannot downgrade K8s version)
- ❌ **Testing limited:** Cannot test against exact prod workload (staging ≠ prod scale)

**Verdict:** **Best fit for 99.9% SLA.** Cost-effective, AWS-supported, downtime risk mitigated by testing + maintenance window.

---

#### Option 2: Blue-Green Cluster Upgrade

**How it works:**
1. Provision **new EKS cluster** (1.37) alongside existing cluster (1.36)
2. Deploy workloads to new cluster (ArgoCD syncs from Git)
3. Test new cluster (smoke tests, integration tests)
4. **Cutover:** Route 53 DNS flip (blue → green)
5. Monitor new cluster (24-48 hours)
6. Decommission old cluster

**Pros:**
- ✅ **Zero-downtime guarantee:** Old cluster remains online during testing
- ✅ **Instant rollback:** DNS flip back to old cluster if issues found
- ✅ **Full production testing:** Can run real traffic through new cluster (canary deployment)

**Cons:**
- ❌ **Expensive:** 2× infrastructure cost during cutover (1-2 weeks overlap) = **$10,000-$15,000** per upgrade
- ❌ **Operational complexity:** Manage 2 clusters (monitoring, alerting, IAM, DNS)
- ❌ **Stateful service complexity:** Databases (RDS, ElastiCache) must be accessible from both clusters (networking complexity)
- ❌ **Not needed for 99.9% SLA:** In-place upgrade downtime (<1 hour) fits within 43 min/month budget

**Verdict:** **Overkill for 99.9% SLA.** Use blue-green only if **zero-downtime is mandatory** (99.99%+ SLA) or if high-risk upgrade (major API deprecations).

---

### Part 2: Upgrade Cadence

#### Option 1: Every Kubernetes Release (Aggressive)

**Cadence:** Upgrade within 1 month of EKS release (e.g., K8s 1.37 released Aug 2026 → upgrade by Sep 2026)

**Pros:**
- ✅ **Latest features:** Access to new K8s features immediately
- ✅ **Shorter upgrade diff:** 1.36 → 1.37 = fewer API deprecations than 1.36 → 1.38

**Cons:**
- ❌ **Testing burden:** 3 upgrades/year = quarterly disruption (dev, staging, prod testing)
- ❌ **Stability risk:** Early adoption = hit bugs (wait for .1 or .2 patch release)
- ❌ **Addon lag:** Third-party addons (Karpenter, ArgoCD) may not support new version immediately

**Verdict:** **Too aggressive** for financial services. Stability > bleeding-edge features.

---

#### Option 2: Within 6 Months of Release (CHOSEN)

**Cadence:** Upgrade within 6 months of EKS release (stay in first half of standard support window)

**Example timeline:**
- **EKS 1.37 released:** Aug 2026
- **Standard support ends:** Oct 2027 (14 months)
- **Upgrade by:** Feb 2027 (6 months after release)

**Pros:**
- ✅ **Stability:** Wait for .2 or .3 patch release (early bugs fixed)
- ✅ **Addon compatibility:** Third-party addons have 6 months to release compatible versions
- ✅ **Balanced:** Not too aggressive (3× upgrades/year), not too conservative (avoid extended support)
- ✅ **Cost:** Stay within free standard support (avoid $438/month extended support)

**Cons:**
- ❌ **Trailing edge:** Miss latest K8s features for 6 months (acceptable trade-off for stability)

**Verdict:** **Best balance** for production financial services platform. Stability + cost optimization.

---

#### Option 3: Annual Upgrades (Conservative)

**Cadence:** Upgrade once per year (skip 1-2 versions, e.g., 1.36 → 1.38)

**Pros:**
- ✅ **Lowest disruption:** One maintenance window per year

**Cons:**
- ❌ **Large upgrade diff:** Skipping versions = more API deprecations, higher breakage risk
- ❌ **Extended support cost:** May push into extended support ($438/month) if upgrade delayed
- ❌ **AWS recommendation:** AWS recommends upgrading within standard support window (14 months = max 1 version skip)

**Verdict:** **Too conservative.** Skipping versions increases risk (large change diff, untested addon combinations).

---

### Part 3: Node Refresh Strategy

#### Option 1: Karpenter Drift (CHOSEN for App Workloads)

**How it works:**
- Update NodePool: `spec.template.spec.kubelet.kubernetesVersion: 1.37`
- Karpenter marks old nodes as **drifted**
- Karpenter provisions new nodes (1.37), drains old nodes gracefully (respect PDBs), terminates old nodes

**Pros:**
- ✅ **Automatic:** No manual intervention (Karpenter handles entire refresh)
- ✅ **Graceful:** Respects PDBs, waits for pod termination grace period (30s default)
- ✅ **Fast:** New nodes provisioned in <60s (vs MNG rolling update ~3-5 min/node)
- ✅ **Cost-optimized:** Karpenter consolidates pods onto fewer new nodes (bin-packing)

**Cons:**
- ❌ **Risk:** If Karpenter has bug, entire fleet refresh could fail (mitigated by MNG hosting Karpenter pod)

**Verdict:** **Best for app workloads** (90% of cluster capacity). Fast, automatic, cost-optimized.

---

#### Option 2: MNG Rolling Update (CHOSEN for Platform Workloads)

**How it works:**
- Update MNG launch template (new AMI with kubelet 1.37)
- EKS performs rolling update (max unavailable: 1)
- EKS drains node, waits for pods to terminate, launches new node, repeats

**Pros:**
- ✅ **AWS-managed:** EKS handles drain, wait, launch sequence (less operational risk)
- ✅ **Predictable:** Fixed rolling update (one node at a time)
- ✅ **Critical workloads:** Platform services (Karpenter, ArgoCD) on MNG = stable during upgrade

**Cons:**
- ❌ **Slower:** ~3-5 min per node (vs Karpenter <60s)
- ❌ **Manual trigger:** Must update launch template + initiate rolling update

**Verdict:** **Use for platform MNG** (3 nodes, hosting Karpenter, ArgoCD, observability). Predictable, stable.

---

## Rationale

**Why In-Place Upgrades?**

1. **Cost:** Blue-green = $10,000-$15,000 per upgrade (2× infra for 1-2 weeks). At 2 upgrades/year = **$20,000-$30,000/year** vs $0 for in-place. Cost not justified for 99.9% SLA (43 min downtime/month budget).

2. **AWS-supported:** EKS guarantees in-place upgrade path. No need to manually migrate resources (Velero backup/restore). Control plane upgrade is AWS-managed (rolling, multi-AZ, minimal downtime).

3. **Simplicity:** Single cluster, single upgrade procedure (dev → staging → prod). Blue-green = manage 2 clusters, complex cutover (DNS, stateful services).

**Why 6-Month Cadence?**

1. **Stability:** Wait for .2 or .3 patch release (e.g., 1.37.2) = early bugs fixed. Financial services prioritizes **stability over features**.

2. **Addon compatibility:** Third-party addons (Karpenter, ArgoCD, Datadog Agent) need time to release compatible versions. 6 months = sufficient lead time.

3. **Cost:** Stay within standard support (14 months free) = upgrade every 6 months = comfortably within window. Avoid extended support ($438/month).

4. **AWS best practice:** AWS recommends upgrading **within first 9 months** of version release (stay in first 2/3 of standard support). 6 months = conservative cushion.

**Why Karpenter Drift for Nodes?**

Karpenter drift = **automatic, fast, cost-optimized**. Alternative (manual drain + terminate) = error-prone, slow. MNG rolling update = only for platform services (static capacity, critical workloads).

---

## Consequences

### Positive

- ✅ **Cost-optimized:** $0 per upgrade (vs $10,000-$15,000 for blue-green)
- ✅ **Stable:** 6-month cadence = wait for patch releases, addon compatibility
- ✅ **Simple:** In-place upgrade = single cluster, AWS-managed control plane
- ✅ **Automated:** Karpenter drift = automatic node refresh (no manual intervention)
- ✅ **Compliance:** Testing sequence (dev → staging → prod) + maintenance window + rollback plan = SOC2 CC8.1 (change management)

### Negative

- ❌ **Downtime risk:** In-place upgrade = 15 min control plane + 30-60 min node refresh (PDB violations possible)
- ❌ **No instant rollback:** Control plane upgrade irreversible (cannot downgrade K8s version)
- ❌ **Testing gap:** Staging ≠ prod scale (cannot fully test at 1000-pod scale)

### Mitigations

- **Downtime risk:** Schedule upgrades during maintenance window (Sunday 02:00-06:00 SGT, lowest traffic). Enforce PDBs (minAvailable: 2 for critical services). Test in staging first (validate PDB behavior).
- **No rollback:** Pre-upgrade snapshot (Velero full backup). If critical issue, restore workloads to pre-upgrade state (ArgoCD rollback). Document runbook for emergency mitigation (e.g., disable failing addon, scale down problematic workload).
- **Testing gap:** Run load tests in staging (simulate prod traffic). Canary deployment in prod (upgrade dev + staging first, wait 1 week, monitor metrics before upgrading prod).

---

## Implementation Details

### Upgrade Runbook (In-Place)

**Pre-Upgrade (1 week before)**

1. **Review EKS release notes:** https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html
   - API deprecations (e.g., FlowSchema v1beta2 removed in 1.29)
   - Breaking changes (e.g., seccomp default behavior)
   - New features (e.g., SidecarContainers beta in 1.29)

2. **Update client tools:**
   ```bash
   # kubectl
   curl -LO "https://dl.k8s.io/release/v1.37.0/bin/linux/amd64/kubectl"
   sudo install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl
   
   # Helm
   curl https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
   
   # AWS CLI
   pip install --upgrade awscli
   ```

3. **Check addon compatibility:**
   - VPC CNI: https://docs.aws.amazon.com/eks/latest/userguide/managing-vpc-cni.html
   - Karpenter: https://karpenter.sh/docs/upgrading/compatibility/
   - ArgoCD: https://argo-cd.readthedocs.io/en/stable/operator-manual/installation/
   - Datadog Agent: https://docs.datadoghq.com/containers/kubernetes/

4. **Backup cluster state:**
   ```bash
   # Velero on-demand backup
   velero backup create pre-upgrade-1-37-$(date +%Y%m%d) --wait
   
   # Verify backup
   velero backup describe pre-upgrade-1-37-$(date +%Y%m%d)
   ```

5. **Notify stakeholders:**
   - Email: Platform team, SRE, application teams
   - Slack: #platform-announcements
   - Content: "EKS 1.36 → 1.37 upgrade scheduled Sunday 2026-XX-XX 02:00-06:00 SGT. Expect brief API server restarts (~2 min), node refreshes (~60 min). PDBs will be respected. Rollback plan available."

---

**Upgrade Procedure (Dev Environment)**

**Week 1: Dev Cluster Upgrade**

1. **Upgrade control plane:**
   ```bash
   # Terraform (or eksctl)
   cd terraform/eks-dev
   terraform plan  # Review changes
   terraform apply -target=aws_eks_cluster.main -var eks_version=1.37
   
   # Or eksctl:
   eksctl upgrade cluster --name dev-cluster --version 1.37 --approve
   ```

2. **Upgrade EKS-managed addons:**
   ```bash
   # VPC CNI
   aws eks update-addon --cluster-name dev-cluster --addon-name vpc-cni --addon-version v1.18.0-eksbuild.1
   
   # kube-proxy
   aws eks update-addon --cluster-name dev-cluster --addon-name kube-proxy --addon-version v1.37.0-eksbuild.1
   
   # CoreDNS
   aws eks update-addon --cluster-name dev-cluster --addon-name coredns --addon-version v1.11.1-eksbuild.1
   ```

3. **Upgrade self-managed addons (ArgoCD):**
   ```bash
   # Update Helm chart versions in Git
   # karpenter: 1.12.0 → 1.12.2 (supports K8s 1.37)
   # argocd: 7.7.11 → 7.8.0
   # aws-load-balancer-controller: 1.9.1 → 1.9.2
   
   git commit -m "chore: upgrade addons for K8s 1.37 compatibility"
   git push
   
   # ArgoCD auto-syncs (3 min)
   argocd app sync platform-bootstrap --wait
   ```

4. **Refresh worker nodes (Karpenter):**
   ```bash
   # Update NodePool
   kubectl patch nodepool general-purpose --type merge -p '{"spec":{"template":{"spec":{"kubelet":{"kubernetesVersion":"1.37"}}}}}'
   
   # Karpenter marks old nodes as drifted, begins replacement
   # Monitor drift progress:
   kubectl get nodes -L karpenter.sh/version,karpenter.k8s.aws/instance-type
   
   # Wait for all nodes to refresh (~30 min for 10-node dev cluster)
   watch kubectl get nodes
   ```

5. **Validate services:**
   ```bash
   # API server health
   kubectl get --raw /healthz
   
   # Addon health
   kubectl get pods -A | grep -v Running
   
   # Workload health
   kubectl get pods -n team-payments-dev
   
   # Smoke tests
   curl https://dev-api.example.com/health
   ```

6. **Monitor metrics (24 hours):**
   - Datadog: API latency, error rate, pod restarts
   - Prometheus: Karpenter provisioning duration, pod scheduling latency
   - CloudWatch: Control plane metrics (API server request latency)

---

**Week 2: Staging Cluster Upgrade**

Repeat steps 1-6 for staging environment.

**Additional validation:**
- **Load testing:** Simulate prod traffic (JMeter, k6, or similar)
- **PDB validation:** Verify critical services maintained minAvailable during node refresh
- **Integration tests:** Run full test suite (API tests, end-to-end flows)

---

**Week 3: Production Cluster Upgrade**

**Maintenance Window: Sunday 02:00-06:00 SGT**

1. **Pre-upgrade checklist (01:45 SGT):**
   - [ ] Velero backup complete (verified)
   - [ ] Stakeholders notified (email, Slack)
   - [ ] On-call engineer available (PagerDuty)
   - [ ] Rollback runbook ready
   - [ ] Monitoring dashboards open (Datadog, CloudWatch)

2. **Upgrade control plane (02:00 SGT):**
   ```bash
   terraform apply -target=aws_eks_cluster.main -var eks_version=1.37
   # Expected duration: 15 min
   ```

3. **Upgrade EKS-managed addons (02:20 SGT):**
   ```bash
   aws eks update-addon --cluster-name prod-cluster --addon-name vpc-cni --addon-version v1.18.0-eksbuild.1 &
   aws eks update-addon --cluster-name prod-cluster --addon-name kube-proxy --addon-version v1.37.0-eksbuild.1 &
   aws eks update-addon --cluster-name prod-cluster --addon-name coredns --addon-version v1.11.1-eksbuild.1 &
   wait
   # Expected duration: 10 min (parallel)
   ```

4. **Upgrade self-managed addons (02:35 SGT):**
   ```bash
   argocd app sync platform-bootstrap --wait
   # Expected duration: 5 min
   ```

5. **Refresh worker nodes (02:45 SGT):**
   ```bash
   # Karpenter (app workloads)
   kubectl patch nodepool general-purpose --type merge -p '{"spec":{"template":{"spec":{"kubelet":{"kubernetesVersion":"1.37"}}}}}'
   
   # MNG (platform workloads) - rolling update (max unavailable: 1)
   aws eks update-nodegroup-version --cluster-name prod-cluster --nodegroup-name platform-services --kubernetes-version 1.37
   
   # Expected duration: 60 min (Karpenter fast, MNG slow but safe)
   ```

6. **Validate services (03:45 SGT):**
   ```bash
   # API server health
   kubectl get --raw /healthz
   
   # Addon health
   kubectl get pods -A | grep -v Running
   
   # Critical workloads
   kubectl get pods -n team-payments-prod -l tier=critical
   
   # Smoke tests
   for svc in payment-api wallet-service fraud-detection; do
     curl -sf https://api.example.com/$svc/health || echo "$svc FAILED"
   done
   
   # PDB status (verify no violations)
   kubectl get pdb -A
   ```

7. **Monitor metrics (04:00-06:00 SGT):**
   - Datadog: Real-time dashboards (error rate, latency p95, pod restarts)
   - Prometheus: Karpenter metrics (provisioning failures, consolidation events)
   - CloudWatch Alarms: Trigger if pod CrashLoopBackOff, node CPU >90%, API latency >500ms
   - PagerDuty: On-call ready for alerts

8. **Post-upgrade report (06:00 SGT):**
   ```
   EKS 1.36 → 1.37 Upgrade Complete
   
   - Control plane: 15 min (02:00-02:15)
   - EKS addons: 10 min (02:20-02:30)
   - Self-managed addons: 5 min (02:35-02:40)
   - Node refresh: 60 min (02:45-03:45)
   - Total downtime: 0 min (no API server downtime detected)
   - Pod restarts: 12 (expected, rolling node refresh)
   - PDB violations: 0
   - Incidents: None
   
   Status: ✅ SUCCESS
   ```

---

### Rollback Plan

**Scenario 1: Control plane upgrade breaks critical addon (e.g., Karpenter)**

**Problem:** Karpenter incompatible with K8s 1.37, cluster cannot scale.

**Rollback (CANNOT downgrade control plane, must fix forward):**
1. **Disable Karpenter:**
   ```bash
   kubectl scale deployment karpenter -n karpenter --replicas=0
   ```
2. **Provision nodes manually (temporary):**
   ```bash
   # Emergency MNG (On-Demand, no autoscaling)
   eksctl create nodegroup --cluster prod-cluster --name emergency --nodes 10 --nodes-min 10 --nodes-max 10
   ```
3. **Fix Karpenter:**
   - Upgrade Karpenter to compatible version (check release notes)
   - Or revert Karpenter config to known-good state
4. **Re-enable Karpenter:**
   ```bash
   kubectl scale deployment karpenter -n karpenter --replicas=2
   ```
5. **Remove emergency MNG:**
   ```bash
   eksctl delete nodegroup --cluster prod-cluster --name emergency
   ```

**Scenario 2: Workload breaks due to API deprecation**

**Problem:** Payment-api uses deprecated API (e.g., FlowSchema v1beta2), fails to start after upgrade.

**Rollback (workload-level, not control plane):**
1. **ArgoCD rollback:**
   ```bash
   argocd app rollback payment-api --to <previous-commit-sha>
   ```
2. **Or manual rollback:**
   ```bash
   kubectl rollout undo deployment payment-api -n team-payments-prod
   ```
3. **Fix application code:**
   - Update manifests to use new API version (FlowSchema v1)
   - Test in dev/staging
   - Re-deploy to prod

**Scenario 3: Complete disaster (cluster unusable)**

**Problem:** Multiple critical failures, cluster completely broken.

**Emergency rollback (restore from Velero backup):**
1. **Provision new EKS cluster (1.36):**
   ```bash
   terraform apply -var eks_version=1.36 -target=aws_eks_cluster.emergency
   ```
2. **Restore Velero backup:**
   ```bash
   velero restore create --from-backup pre-upgrade-1-37-20260615 --wait
   ```
3. **Failover DNS:**
   ```bash
   # Route 53 to emergency cluster ALB
   aws route53 change-resource-record-sets --hosted-zone-id Z123456 --change-batch file://failover-to-emergency.json
   ```
4. **RTO:** ~2 hours (provision cluster + restore backup + DNS propagation)

---

## Testing & Validation

### Pre-Upgrade Testing (Staging)

**1 week before prod upgrade:**

1. **API deprecation check:**
   ```bash
   # Pluto (detect deprecated API usage)
   pluto detect-all-in-cluster --target-versions k8s=v1.37.0
   
   # Output: Lists all resources using deprecated APIs
   ```

2. **Load testing:**
   ```bash
   # k6 (simulate prod traffic)
   k6 run --vus 100 --duration 30m load-test.js
   
   # Monitor: API latency, error rate, pod CPU/memory
   ```

3. **PDB validation:**
   ```bash
   # Verify PDBs exist for critical services
   kubectl get pdb -A
   
   # Test PDB enforcement (drain node, verify min replicas maintained)
   kubectl drain <node> --ignore-daemonsets --delete-emptydir-data
   kubectl get pods -n team-payments-staging -l app=payment-api
   # Expected: minAvailable replicas still running on other nodes
   ```

4. **Addon compatibility:**
   - Karpenter: Check release notes (https://karpenter.sh/docs/upgrading/compatibility/)
   - ArgoCD: Verify K8s 1.37 support (https://argo-cd.readthedocs.io/en/stable/operator-manual/installation/)
   - Datadog Agent: Check compatibility matrix

---

## Monitoring & Alerts

| Metric | Alert Threshold | Action |
|--------|----------------|--------|
| **Control plane upgrade duration** | >30 min | Warning (investigate EKS API slowness, retry if stuck) |
| **Node refresh duration** | >90 min | Warning (check Karpenter logs, node provisioning failures) |
| **Pod restarts during upgrade** | >50 | Warning (investigate excessive restarts, PDB violations) |
| **API server errors** | >1% error rate | Critical (rollback if sustained, investigate API compatibility) |
| **Addon health** | Any addon pod not Running >5 min | Critical (investigate compatibility, rollback if critical addon broken) |

---

## Research Sources

- [EKS Kubernetes Versions](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html)
- [EKS Version Lifecycle](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html#kubernetes-release-calendar)
- [Kubernetes Deprecation Policy](https://kubernetes.io/docs/reference/using-api/deprecation-policy/)
- [Karpenter Upgrade Guide](https://karpenter.sh/docs/upgrading/upgrade-guide/)
- [EKS Best Practices: Upgrades](https://aws.github.io/aws-eks-best-practices/upgrades/)

---

## Related ADRs

- ADR-001: Deployment Model (EKS Standard enables in-place upgrades)
- ADR-002: Compute Strategy (Karpenter drift for node refresh)
- ADR-004: Addon Management (ArgoCD for self-managed addon upgrades)
- ADR-008: Disaster Recovery (Velero backups for pre-upgrade snapshots)

---

**Status:** ✅ Accepted  
**Last Updated:** 2026-06-08
