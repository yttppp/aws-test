# ADR-003: Networking Model

| Status | Accepted |
|--------|----------|
| **Date** | 2026-06-08 |
| **Deciders** | Platform Architecture Team, Network Engineering |
| **Technical Story** | Select VPC CNI mode and ingress pattern for 500-1000 pod scale with private networking |

---

## Context

EKS networking must support:
- **Scale:** 500-1000 pods steady state, 2000+ pods future headroom
- **Private-by-default:** Worker nodes in private subnets, no public IPs
- **IP efficiency:** Limited VPC CIDR space (/16 VPC, /19 private subnets per AZ)
- **Ingress:** External traffic (customer APIs) + internal traffic (service-to-service)
- **Security:** NetworkPolicies for namespace isolation, Security Groups for infrastructure
- **Compliance:** PCI-DSS network segmentation, audit logging (VPC Flow Logs)

**Key decisions:**
1. **VPC CNI mode:** Secondary IP vs Prefix Delegation vs Custom Networking
2. **Ingress pattern:** ALB vs NLB vs Gateway API vs VPC Lattice
3. **NetworkPolicy engine:** Calico vs Cilium vs native VPC CNI NetworkPolicies

---

## Decision

**VPC CNI:** **Prefix Delegation** mode (10x more IPs per node)  
**Ingress:** **Application Load Balancer (ALB)** via AWS Load Balancer Controller  
**NetworkPolicies:** **Calico** (proven, K8s-native, strong community)

---

## Alternatives Considered

### Part 1: VPC CNI Mode

#### Option 1: Secondary IP Mode (Default)

**How it works:**
- Each pod gets a **secondary IP from the VPC subnet** (attached as ENI secondary IP)
- Max pods/node = ENI limit × IPs per ENI
- Example: m5.xlarge = 4 ENIs × 15 IPs = **58 pods/node**

**Pros:**
- ✅ Simple (default EKS behavior)
- ✅ Pods have native VPC IPs (no NAT, direct Security Group support)
- ✅ No learning curve

**Cons:**
- ❌ **IP exhaustion:** 58 pods/node × 50 nodes = 2,900 IPs (exhausts /19 subnet with 8,192 IPs quickly when accounting for ENIs, ALBs, RDS, etc.)
- ❌ **Low pod density:** Cannot efficiently use large instance types (m5.8xlarge maxes at 234 pods, but 32 vCPU × 4 pods/vCPU = 128 pods optimal — wasted capacity)
- ❌ **Scaling limits:** To reach 1000 pods, need ~18 m5.xlarge nodes (uses ~1,044 IPs) — feasible but tight

**Verdict:** **Too IP-hungry for 1000+ pod scale** in a /19 subnet. Risk of IP exhaustion during peak.

---

#### Option 2: Prefix Delegation Mode (CHOSEN)

**How it works:**
- Each ENI gets a **/28 prefix** (16 IPs) instead of individual secondary IPs
- Max pods/node = ENI limit × 16 IPs per prefix
- Example: m5.xlarge = 4 ENIs × 16 IPs = **110 pods/node** (vs 58 default)

**Pros:**
- ✅ **10x more IPs per node:** 110 vs 58 pods/node (m5.xlarge)
- ✅ **IP efficiency:** Reach 1000 pods with ~9 m5.xlarge nodes (vs ~18 with secondary IP) — uses ~144 prefixes × 16 = 2,304 IPs (but actual allocation more efficient due to prefix sharing)
- ✅ **Pod density:** Can run 110 pods on m5.xlarge (matches 4 vCPU × ~27 pods/vCPU realistic workload density)
- ✅ **Future-proof:** Headroom for 2000+ pods without VPC redesign
- ✅ **Cost:** Fewer nodes = lower EC2 costs (Karpenter consolidates more aggressively)

**Cons:**
- ❌ **Complexity:** Must configure VPC CNI `ENABLE_PREFIX_DELEGATION=true`, `WARM_PREFIX_TARGET=1` (minimize IP waste)
- ❌ **IP blocks:** Assigns /28 blocks (16 IPs) even if pod uses 1 IP (but `WARM_PREFIX_TARGET=1` mitigates)
- ❌ **Not compatible with Security Groups for Pods** (SGP) — must choose one or the other

**Verdict:** **Best fit for 1000+ pod scale.** Prefix Delegation is the AWS-recommended approach for dense workloads.

---

#### Option 3: Custom Networking Mode

**How it works:**
- Pods get IPs from a **different CIDR** than nodes (e.g., nodes in 10.100.32.0/19, pods in 100.64.0.0/16)
- Solves IP exhaustion when node CIDR is limited

**Pros:**
- ✅ Unlimited pod IPs (use separate CIDR, e.g., RFC 6598 space 100.64.0.0/10)
- ✅ Can combine with Prefix Delegation for max density

**Cons:**
- ❌ **Complexity:** Requires custom ENIConfig per AZ, separate routing
- ❌ **Not needed:** Our /16 VPC with /19 subnets + Prefix Delegation = sufficient for 2000+ pods
- ❌ **Loss of native VPC features:** Pods not in VPC CIDR, breaks direct pod-to-RDS Security Group rules (need node SG instead)

**Verdict:** **Overkill.** Prefix Delegation solves our IP constraints without Custom Networking complexity.

---

### Part 2: Ingress Pattern

#### Option 1: Application Load Balancer (ALB) — CHOSEN

**How it works:**
- AWS Load Balancer Controller (LBC) watches Ingress resources → creates ALB
- ALB routes HTTP/HTTPS to pods (IP mode: direct to pod IPs, bypassing NodePort)
- Supports WAF, ACM certificates, path-based routing, host-based routing

**Pros:**
- ✅ **Layer 7 (HTTP/HTTPS):** Path-based routing, host headers, query params
- ✅ **WAF integration:** AWS WAF v2 (OWASP Top 10, rate limiting, geo-blocking)
- ✅ **ACM certificates:** Auto-renewal TLS certs, TLS 1.2+ enforcement
- ✅ **Cost-effective:** Pay per LCU (Load Balancer Capacity Unit), cheaper than NLB for HTTP
- ✅ **Security:** Integrates with AWS Shield Standard (DDoS protection, free)
- ✅ **Compliance:** PCI-DSS requires TLS termination + WAF — ALB natively supports both

**Cons:**
- ❌ **HTTP/HTTPS only:** Cannot route TCP/UDP (but we don't need this — all external traffic is HTTPS APIs)
- ❌ **Latency:** ~1-2ms higher than NLB (negligible for API workloads)

**Verdict:** **Perfect fit** for financial services APIs (WAF, TLS, PCI-DSS compliance).

---

#### Option 2: Network Load Balancer (NLB)

**Pros:**
- ✅ Layer 4 (TCP/UDP) — supports non-HTTP protocols
- ✅ Ultra-low latency (<1ms)
- ✅ Static IPs (useful for firewall allowlists)

**Cons:**
- ❌ **No WAF support** (PCI-DSS risk — need separate WAF appliance)
- ❌ **No path-based routing** (need separate NLB per service or use host-based routing)
- ❌ **Cost:** Higher per connection vs ALB for HTTP workloads

**Verdict:** Use NLB only for **non-HTTP protocols** (gRPC with HTTP/2, TCP databases). For external HTTPS APIs, ALB is superior.

---

#### Option 3: Gateway API (Kubernetes-native)

**Pros:**
- ✅ Next-gen Kubernetes standard (replaces Ingress)
- ✅ Multi-tenancy friendly (HTTPRoute per namespace)
- ✅ Role-based access (platform team manages Gateway, app teams manage Routes)

**Cons:**
- ❌ **Immature:** AWS Gateway API Controller is newer than LBC (less battle-tested)
- ❌ **Limited AWS integration:** No WAF, ACM cert integration (as of June 2026, check latest docs)
- ❌ **Migration cost:** Team must learn new API

**Verdict:** **Evaluate in 12-18 months** when Gateway API Controller matures. Stick with ALB + Ingress for now (proven, compliance-ready).

---

#### Option 4: VPC Lattice

**Pros:**
- ✅ Service-to-service routing across VPCs/accounts (no peering required)
- ✅ IAM-based auth (no mutual TLS complexity)

**Cons:**
- ❌ **Not for external ingress** (VPC Lattice is for internal service mesh, not internet-facing)
- ❌ **Cost:** Per-GB data processing charges
- ❌ **Overkill:** We're single VPC to start, not multi-VPC service mesh

**Verdict:** **Not applicable** for external API ingress. Consider for future multi-VPC service-to-service routing.

---

### Part 3: NetworkPolicy Engine

#### Option 1: Calico — CHOSEN

**Pros:**
- ✅ **K8s-native:** Standard NetworkPolicy API (no vendor lock-in)
- ✅ **Battle-tested:** Used by thousands of EKS clusters
- ✅ **Strong community:** Active CNCF project, extensive docs
- ✅ **Performance:** eBPF mode (if enabled) for high throughput
- ✅ **Compliance:** PCI-DSS network segmentation via namespace isolation

**Cons:**
- ❌ **Operational overhead:** Self-managed (must deploy Calico DaemonSet, manage config)

**Verdict:** **Best balance** of features, community, and K8s API compliance.

---

#### Option 2: Cilium

**Pros:**
- ✅ eBPF-native (highest performance)
- ✅ Rich features (Layer 7 policies, service mesh capabilities)

**Cons:**
- ❌ **Complexity:** Replaces VPC CNI entirely (risky migration)
- ❌ **AWS integration loss:** Breaks Pod Identity, Security Groups for Pods
- ❌ **Overkill:** We don't need Layer 7 NetworkPolicies (handle via Kyverno + ALB WAF)

**Verdict:** **Too disruptive** to replace VPC CNI. Calico is sufficient.

---

#### Option 3: VPC CNI Native NetworkPolicies

**Pros:**
- ✅ No additional DaemonSet (VPC CNI handles it)
- ✅ AWS-supported

**Cons:**
- ❌ **Feature-limited:** Basic policies only (no egress CIDR matching, no global policies)
- ❌ **Less mature:** Launched 2023, fewer production deployments vs Calico

**Verdict:** **Not feature-complete** for multi-tenant isolation. Calico is more proven.

---

## Rationale

### Why Prefix Delegation?

**IP math:**
- **/19 subnet:** 8,192 IPs per AZ × 3 AZs = 24,576 IPs total (but reserved IPs, ALBs, RDS, etc. consume ~2,000)
- **Secondary IP mode:** 1000 pods ÷ 58 pods/node = **18 nodes** × 58 IPs = **1,044 IPs used** (manageable but tight)
- **Prefix Delegation mode:** 1000 pods ÷ 110 pods/node = **9 nodes** × ~2.5 prefixes/node × 16 IPs = **360 IPs allocated** (actual usage lower due to warm pool optimization)

**Why this matters:**
- Prefix Delegation gives **2-3x IP efficiency**, leaving headroom for peak (2000 pods) without VPC redesign
- Future Graviton migration: Graviton instances have higher pod limits with Prefix Delegation (e.g., m7g.xlarge = 110 pods vs m5.xlarge = 58 secondary IP)

**Compliance note:** PCI-DSS requires network segmentation — Prefix Delegation + Calico NetworkPolicies = compliant (pods in VPC, policies enforced).

### Why ALB?

**PCI-DSS requirements:**
1. **TLS termination:** ACM certificates (TLS 1.2+, strong ciphers) — ALB native
2. **WAF:** Block OWASP Top 10 (SQL injection, XSS, etc.) — AWS WAF v2 integrates with ALB
3. **Logging:** Access logs to S3 (PCI audit trail) — ALB supports this

**Cost:** ALB LCU pricing = $0.008/LCU-hour (1 LCU = 25 new connections/sec or 3,000 active connections or 1 GB/hour). For 500-1000 pod cluster, estimated **$50-$100/month** per ALB (cheaper than NLB for HTTP workloads).

### Why Calico?

**Namespace isolation requirement:** Each tenant team's namespace must be isolated (default deny ingress, allow only from ingress controller + same namespace + platform monitoring).

**Calico NetworkPolicy example:**
```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: team-payments-prod
spec:
  podSelector: {}
  policyTypes:
  - Ingress
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          name: team-payments-prod  # Same namespace
    - namespaceSelector:
        matchLabels:
          name: ingress-nginx  # Ingress controller
    - namespaceSelector:
        matchLabels:
          name: monitoring  # Platform monitoring
```

**Why not Cilium?** Replacing VPC CNI breaks Pod Identity (requires IRSA fallback), breaks Security Groups for Pods (future option), and adds migration risk. **Calico works alongside VPC CNI** = no risk.

---

## Consequences

### Positive

- ✅ **IP efficiency:** 2-3x better than secondary IP mode, headroom for 2000+ pods
- ✅ **Cost savings:** Fewer nodes due to higher pod density (110 vs 58 pods/node)
- ✅ **Compliance:** ALB + WAF + TLS = PCI-DSS ready, Calico NetworkPolicies = segmentation
- ✅ **Security:** Namespace isolation (NetworkPolicies), DDoS protection (AWS Shield), WAF (OWASP rules)
- ✅ **Scalability:** Can grow to 2000+ pods without VPC redesign
- ✅ **Future-proof:** Graviton instances + Prefix Delegation = max pod density

### Negative

- ❌ **VPC CNI complexity:** Must configure Prefix Delegation (`ENABLE_PREFIX_DELEGATION=true`, `WARM_PREFIX_TARGET=1`)
- ❌ **Calico operational overhead:** Manage Calico DaemonSet, NetworkPolicy templates
- ❌ **No Security Groups for Pods:** Prefix Delegation incompatible with SGP (not needed for now, but blocks future option)

### Mitigations

- **VPC CNI config:** Terraform module handles Prefix Delegation setup, ArgoCD manages VPC CNI addon
- **Calico ops:** Deploy via Helm (EKS addon or self-managed), provide NetworkPolicy templates per tenant
- **Testing:** Validate pod density in dev environment (110 pods on m5.xlarge, ensure no kubelet issues)

---

## Implementation Details

### VPC CNI Configuration (Prefix Delegation)

```yaml
# VPC CNI DaemonSet env vars (managed by EKS addon or Helm)
env:
- name: ENABLE_PREFIX_DELEGATION
  value: "true"
- name: WARM_PREFIX_TARGET
  value: "1"  # Keep 1 warm prefix per node (16 IPs buffer)
- name: WARM_IP_TARGET
  value: "5"   # Keep 5 warm IPs (minimize waste)
- name: MINIMUM_IP_TARGET
  value: "10"  # Minimum IPs to maintain
```

**Kubelet max-pods:** Set `--max-pods=110` in node launch template (EKS defaults to 110 with Prefix Delegation on supported instance types).

### ALB Ingress Example

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: payment-api
  namespace: team-payments-prod
  annotations:
    alb.ingress.kubernetes.io/scheme: internet-facing
    alb.ingress.kubernetes.io/target-type: ip  # Direct to pod IPs
    alb.ingress.kubernetes.io/listen-ports: '[{"HTTPS":443}]'
    alb.ingress.kubernetes.io/ssl-policy: ELBSecurityPolicy-TLS13-1-2-2021-06
    alb.ingress.kubernetes.io/certificate-arn: arn:aws:acm:ap-southeast-1:123456789012:certificate/abc123
    alb.ingress.kubernetes.io/wafv2-acl-arn: arn:aws:wafv2:ap-southeast-1:123456789012:regional/webacl/payment-api-waf/a1b2c3d4
    alb.ingress.kubernetes.io/security-groups: sg-0a1b2c3d4e5f6g7h8  # ALB SG (allow 443 from 0.0.0.0/0)
spec:
  ingressClassName: alb
  rules:
  - host: api.example.com
    http:
      paths:
      - path: /payments
        pathType: Prefix
        backend:
          service:
            name: payment-api
            port:
              number: 8080
```

### Calico NetworkPolicy (Tenant Isolation)

```yaml
# Kyverno generates this when namespace created
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-all
  namespace: team-payments-prod
spec:
  podSelector: {}
  policyTypes:
  - Ingress
  - Egress
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-same-namespace
  namespace: team-payments-prod
spec:
  podSelector: {}
  policyTypes:
  - Ingress
  ingress:
  - from:
    - podSelector: {}  # Same namespace
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-from-ingress
  namespace: team-payments-prod
spec:
  podSelector:
    matchLabels:
      app.kubernetes.io/name: payment-api  # Only API pods
  policyTypes:
  - Ingress
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          name: aws-load-balancer-controller
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns
  namespace: team-payments-prod
spec:
  podSelector: {}
  policyTypes:
  - Egress
  egress:
  - to:
    - namespaceSelector:
        matchLabels:
          name: kube-system
    ports:
    - protocol: UDP
      port: 53
```

---

## Monitoring & Validation

| Metric | Target | Alert Threshold |
|--------|--------|----------------|
| **Pod density** | ~80 pods/node (m5.xlarge with 110 max) | <40 pods/node = underutilization |
| **IP allocation** | <50% of /19 subnet used | >70% = investigate IP waste |
| **ALB latency (p95)** | <200ms | >500ms = investigate backend health |
| **NetworkPolicy denies** | <10/min (unexpected traffic) | >50/min = policy misconfiguration or attack |
| **VPC CNI errors** | 0 | >5/min = prefix exhaustion, IPAMD issues |

**Validation checklist:**
- [ ] 110 pods scheduled on m5.xlarge node (verify kubelet max-pods)
- [ ] ALB health checks pass (target group healthy)
- [ ] WAF blocks SQL injection test (OWASP test suite)
- [ ] NetworkPolicy denies cross-namespace traffic (curl from team-A to team-B pod fails)
- [ ] VPC Flow Logs show pod-to-pod traffic (verify Calico not blocking legitimate traffic)

---

## Research Sources

- [VPC CNI Prefix Delegation](https://docs.aws.amazon.com/eks/latest/userguide/cni-increase-ip-addresses.html)
- [AWS Load Balancer Controller](https://kubernetes-sigs.github.io/aws-load-balancer-controller/)
- [Calico on EKS](https://docs.tigera.io/calico/latest/getting-started/kubernetes/managed-public-cloud/eks)
- [EKS Best Practices: Networking](https://aws.github.io/aws-eks-best-practices/networking/)
- [PCI-DSS Network Segmentation](https://www.pcisecuritystandards.org/pdfs/PCI_DSS_v4-0_Network_Segmentation.pdf)

---

## Related ADRs

- ADR-001: Deployment Model (EKS Standard enables VPC CNI control)
- ADR-002: Compute Strategy (Karpenter benefits from high pod density)
- ADR-005: Security Posture (NetworkPolicies part of defense-in-depth)
- ADR-007: Multi-Tenancy (NetworkPolicies enforce tenant isolation)

---

**Status:** ✅ Accepted  
**Last Updated:** 2026-06-08
