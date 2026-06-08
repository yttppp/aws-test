# ADR-005: Security Posture

| Status | Accepted |
|--------|----------|
| **Date** | 2026-06-08 |
| **Deciders** | Platform Architecture Team, Security Team, Compliance Officer |
| **Technical Story** | Define comprehensive security architecture for regulated financial services EKS platform (PCI-DSS, SOC2, ISO 27001, MAS TRM) |

---

## Context

Financial services platform handling **Restricted data** (PII, payment data, credentials) must implement **defense-in-depth security** across:
- **IAM:** Pod-level permissions (least privilege, no shared credentials)
- **Pod Security:** Prevent privileged containers, host access, capability escalation
- **Secrets Management:** Never store secrets in Git or container images, encrypted at rest
- **Encryption:** At-rest (EBS, etcd, RDS) + in-transit (TLS, mTLS consideration)
- **Network Security:** Private subnets, NetworkPolicies, Security Groups
- **Policy Enforcement:** Admission control (block non-compliant workloads)
- **Audit Logging:** All API requests, authentication events, secret access

**Compliance frameworks:**
- **PCI-DSS v4.0:** Payment card data protection (encryption, access control, network segmentation, audit logging)
- **SOC2 Type II:** Security, availability, confidentiality controls (change management, incident response, access control)
- **ISO 27001:** Information security management (risk assessment, asset inventory, cryptographic controls)
- **MAS TRM:** Monetary Authority of Singapore technology risk guidelines (cyber resilience, BC/DR, security testing)

**Key security decisions:**
1. **IAM model:** Pod Identity vs IRSA vs mixed
2. **Pod security enforcement:** PSA levels (restricted, baseline, privileged)
3. **Policy engine:** Kyverno vs Gatekeeper (OPA) vs both
4. **Secrets approach:** ESO vs Secrets Store CSI vs direct SDK access
5. **Encryption:** Scope of KMS CMK usage
6. **mTLS:** Service mesh (Istio, Linkerd) vs app-level vs optional

---

## Decision

**IAM:** **Pod Identity** (EKS-native, simpler than IRSA)  
**Pod Security:** **PSA `restricted`** (tenant namespaces), **PSA `baseline`** (platform namespaces)  
**Policy Engine:** **Kyverno** (K8s-native, easier to write/maintain than OPA)  
**Secrets:** **External Secrets Operator (ESO)** syncing from **AWS Secrets Manager**  
**Encryption:** **KMS CMK** for etcd, EBS, ECR, Secrets Manager, CloudWatch Logs, OpenSearch  
**mTLS:** **Optional** (not enforced initially, consider for Restricted data workloads via service mesh)

---

## Alternatives Considered

### Part 1: IAM Model

#### Option 1: Pod Identity (CHOSEN)

**How it works:**
- EKS-native (no OIDC token volume mounts, no webhook)
- Pod → EKS Pod Identity Agent (DaemonSet) → AssumeRole → AWS service
- Simple association: `ServiceAccount` → IAM role (via EKS API)

**Pros:**
- ✅ **Simpler than IRSA:** No OIDC token volumes, no webhook, no trust policy conditions
- ✅ **EKS-native:** Recommended for new clusters (launched Nov 2023)
- ✅ **Session tags:** Supports `eks:cluster-name`, `eks:namespace`, `eks:serviceaccount` (fine-grained CloudTrail logging)
- ✅ **Role chaining:** Can assume roles in other accounts (cross-account access)
- ✅ **Faster setup:** No OIDC provider, simpler Terraform

**Cons:**
- ❌ **Not supported on Fargate:** If we add Fargate later, must use IRSA (but we're not using Fargate per ADR-001)
- ❌ **Newer:** Less battle-tested than IRSA (2 years old vs IRSA 5+ years), though widely adopted by 2026

**Verdict:** **Best choice for new EKS Standard clusters.**

---

#### Option 2: IRSA (IAM Roles for Service Accounts)

**How it works:**
- OIDC provider per cluster → `ServiceAccount` gets OIDC token (mounted volume) → AssumeRoleWithWebIdentity → AWS service
- Trust policy requires specific OIDC conditions (namespace, serviceaccount name)

**Pros:**
- ✅ **Battle-tested:** Used since 2019, proven at scale
- ✅ **Fargate support:** Works with Fargate (Pod Identity doesn't)

**Cons:**
- ❌ **Complex trust policies:** Easy to misconfigure (wildcard conditions = security risk)
- ❌ **OIDC token lifecycle:** Tokens mounted as volumes, must handle rotation
- ❌ **Verbose:** Trust policy per role (repetitive OIDC conditions)
- ❌ **No session tags:** Cannot filter CloudTrail by namespace/serviceaccount (Pod Identity has this)

**Verdict:** Use IRSA only for **legacy clusters** or **Fargate workloads**. Pod Identity is simpler for new Standard EKS.

---

#### Option 3: Node IAM Role (Anti-Pattern)

**How it works:**
- All pods on a node inherit the node's IAM role permissions

**Cons:**
- ❌ **Blast radius:** Any pod can access any AWS resource the node role has (e.g., all pods can read all Secrets Manager secrets)
- ❌ **Least privilege violation:** Cannot scope permissions per workload
- ❌ **PCI-DSS non-compliant:** Requirement 7 (restrict access by business need-to-know) = failed

**Verdict:** **Never use for application workloads.** Node role should have **minimal permissions** (EC2, ECR pull, CloudWatch logs, SSM Session Manager only).

---

### Part 2: Pod Security Enforcement

#### Option 1: Pod Security Admission (PSA) — CHOSEN

**How it works:**
- Built-in Kubernetes admission controller (no external dependency)
- Three levels: `privileged` (unrestricted), `baseline` (minimally restrictive), `restricted` (hardened)
- Enforced at **namespace level** via labels

**Tenant namespaces:**
```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: team-payments-prod
  labels:
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/audit: restricted
    pod-security.kubernetes.io/warn: restricted
```

**Restricted level enforces:**
- ❌ No privileged containers
- ❌ No hostPath volumes, hostNetwork, hostPID, hostIPC
- ❌ No capabilities (except `NET_BIND_SERVICE` if needed)
- ✅ Must drop ALL capabilities
- ✅ Must run as non-root user
- ✅ Must set seccomp profile (`RuntimeDefault`)
- ✅ Read-only root filesystem (unless explicitly writable volumes)

**Platform namespaces** (Karpenter, LBC, observability):
```yaml
pod-security.kubernetes.io/enforce: baseline
```

**Baseline allows:**
- ✅ Some capabilities (e.g., `SYS_ADMIN` for CSI drivers)
- ✅ hostPath for specific use cases (observability agents)
- ✅ hostNetwork for ingress controllers

**Pros:**
- ✅ **Built-in:** No external dependency (PodSecurityPolicy is deprecated, PSA is replacement)
- ✅ **K8s-native:** Part of core Kubernetes (GA since 1.25)
- ✅ **Compliance:** PCI-DSS Requirement 2.2 (secure configurations) = PSA restricted mode

**Cons:**
- ❌ **Namespace-scoped only:** Cannot enforce at pod level (but Kyverno can add pod-level checks)
- ❌ **No exemptions:** Cannot allow specific pods to bypass (but Kyverno can handle exceptions)

**Verdict:** **PSA is the standard.** Use `restricted` for tenants, `baseline` for platform.

---

### Part 3: Policy Engine

#### Option 1: Kyverno — CHOSEN

**How it works:**
- Kubernetes-native admission controller (CRDs: `ClusterPolicy`, `Policy`)
- YAML-based policies (no Rego, easier to learn than OPA)
- Supports validation, mutation, generation

**Example policies:**
```yaml
# Validation: Block latest image tag
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: disallow-latest-tag
spec:
  validationFailureAction: Enforce
  rules:
  - name: require-image-tag
    match:
      resources:
        kinds:
        - Pod
    validate:
      message: "Using 'latest' tag is not allowed"
      pattern:
        spec:
          containers:
          - image: "!*:latest"
```

```yaml
# Mutation: Inject proxy env vars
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
        - team-*
    mutate:
      patchStrategicMerge:
        spec:
          containers:
          - (name): "*"
            env:
            - name: HTTP_PROXY
              value: "http://proxy.example.com:3128"
```

```yaml
# Generation: Auto-create RBAC when namespace created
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

**Pros:**
- ✅ **K8s-native:** YAML policies (no Rego), easier for K8s-native teams
- ✅ **Strong community:** CNCF Incubating project, active development
- ✅ **Mutation + Generation:** Can modify pods (inject sidecars, env vars) and create resources (RBAC, quotas)
- ✅ **Image verification:** Supports cosign (verify signed images from Harbor)
- ✅ **Audit mode:** Can run in audit mode (report violations without blocking) for gradual rollout

**Cons:**
- ❌ **Less powerful than OPA:** Cannot do complex logic (loops, functions) — but we don't need this
- ❌ **YAML can get verbose:** Complex policies = long YAML (but still easier than Rego)

**Verdict:** **Best fit for K8s-native teams.** Easier to write/maintain than Gatekeeper (OPA).

---

#### Option 2: Gatekeeper (Open Policy Agent)

**Pros:**
- ✅ **Powerful:** Rego language = can express complex logic
- ✅ **Mature:** OPA is widely adopted (CNCF Graduated)

**Cons:**
- ❌ **Steep learning curve:** Rego is not intuitive (harder to onboard team)
- ❌ **No mutation:** Gatekeeper only validates (cannot inject sidecars, env vars) — must use separate tools
- ❌ **No generation:** Cannot auto-create resources (RBAC, quotas) — must use separate tools

**Verdict:** Use OPA only if you need **complex policy logic** (we don't). Kyverno is simpler.

---

#### Option 3: Kyverno + Gatekeeper (Both)

**Use case:** Kyverno for mutation/generation, Gatekeeper for complex validation

**Cons:**
- ❌ **Operational overhead:** Maintain two policy engines
- ❌ **Confusion:** Which policy goes in which engine?

**Verdict:** **Not needed.** Kyverno handles 95% of use cases. Only add Gatekeeper if specific Rego policies are required (e.g., existing policy library).

---

### Part 4: Secrets Management

#### Option 1: External Secrets Operator (ESO) — CHOSEN

**How it works:**
- ESO watches `ExternalSecret` CRDs → syncs from AWS Secrets Manager → creates K8s `Secret` objects
- Pods consume secrets via env vars or volume mounts (standard K8s pattern)

**Example:**
```yaml
apiVersion: external-secrets.io/v1beta1
kind: SecretStore
metadata:
  name: aws-secretsmanager
  namespace: team-payments-prod
spec:
  provider:
    aws:
      service: SecretsManager
      region: ap-southeast-1
      auth:
        jwt:
          serviceAccountRef:
            name: external-secrets-sa  # Pod Identity role
---
apiVersion: external-secrets.io/v1beta1
kind: ExternalSecret
metadata:
  name: db-password
  namespace: team-payments-prod
spec:
  refreshInterval: 1m
  secretStoreRef:
    name: aws-secretsmanager
  target:
    name: db-password
    creationPolicy: Owner
  data:
  - secretKey: password
    remoteRef:
      key: /eks/tenants/payments/db-password
```

**Pros:**
- ✅ **GitOps-friendly:** `ExternalSecret` in Git (no plaintext secrets), ESO syncs from Secrets Manager
- ✅ **K8s-native:** Pods consume standard K8s `Secret` objects (no app code changes)
- ✅ **Rotation support:** Secrets Manager rotation triggers ESO refresh (1 min eventual consistency)
- ✅ **Multi-provider:** Supports Secrets Manager, Parameter Store, Vault, etc. (flexibility)
- ✅ **Audit trail:** Secrets Manager logs all access (CloudTrail), ESO logs sync events

**Cons:**
- ❌ **K8s secret in etcd:** Synced secret stored in etcd (encrypted with KMS CMK, but still in cluster)
- ❌ **Eventual consistency:** Secrets Manager rotation → ESO refresh = 1 min delay (acceptable for most use cases)

**Verdict:** **Best balance** of GitOps, K8s-native patterns, and audit trail.

---

#### Option 2: Secrets Store CSI Driver

**How it works:**
- CSI driver mounts secrets as **volumes** (not K8s `Secret` objects)
- Secrets fetched at pod start, refreshed on pod restart

**Pros:**
- ✅ **Never in etcd:** Secrets not stored in K8s (only in pod memory)
- ✅ **AWS-native:** Supports Secrets Manager, Parameter Store

**Cons:**
- ❌ **Volume-only:** Cannot inject secrets as env vars (app code must read from volume path)
- ❌ **No rotation:** Secrets not refreshed while pod running (must restart pod for new secret)
- ❌ **Not GitOps-friendly:** CSI volume config in pod spec (less declarative than `ExternalSecret`)

**Verdict:** Use CSI Driver only if **secrets must never be in etcd** (ultra-high-security workloads). ESO is more flexible.

---

#### Option 3: Direct SDK Access

**How it works:**
- Application code calls Secrets Manager API directly (e.g., boto3 in Python)

**Pros:**
- ✅ **Never in K8s:** Secrets fetched on-demand by app (most secure)
- ✅ **Real-time rotation:** App can fetch latest secret version on every request

**Cons:**
- ❌ **App code changes:** Every app must integrate SDK (not K8s-native)
- ❌ **Latency:** API call per secret fetch (vs in-memory K8s `Secret`)
- ❌ **Complexity:** App must handle retries, caching, errors

**Verdict:** Use direct SDK only for **ultra-sensitive secrets** (e.g., master encryption keys). ESO is better for 95% of use cases.

---

### Part 5: Encryption

**KMS CMK (Customer-Managed Keys) for:**
- ✅ **EKS etcd:** K8s secrets encrypted at rest
- ✅ **EBS volumes:** Node volumes + persistent volumes
- ✅ **ECR:** Container images
- ✅ **Secrets Manager:** Application secrets
- ✅ **CloudWatch Logs:** Audit logs, application logs
- ✅ **OpenSearch:** Audit log analytics
- ✅ **S3:** Velero backups

**Why CMK vs AWS-managed keys?**
- **Audit:** CloudTrail logs all KMS key usage (who decrypted what, when)
- **Compliance:** PCI-DSS Requirement 3.5 (encryption key management) = CMK required
- **Key rotation:** Automatic annual rotation (AWS-managed keys = 3-year rotation)
- **Access control:** IAM policies + key policies = fine-grained access (e.g., only specific Pod Identity roles can decrypt)

**Key management:**
- **Ownership:** Platform team owns keys (centralized IAM policy)
- **Rotation:** Automatic annual rotation enabled
- **Break-glass:** Platform team IAM role has decrypt access (MFA + audit logged)

---

### Part 6: mTLS (Service-to-Service Encryption)

#### Option 1: No mTLS Initially (CHOSEN)

**Rationale:**
- TLS at ingress (ALB) = external traffic encrypted
- Pod-to-pod traffic = within VPC (VPC CNI network, not internet-routable)
- NetworkPolicies = prevent unauthorized pod-to-pod traffic
- **Complexity:** Service mesh (Istio, Linkerd) adds operational overhead (certificate management, proxy sidecars, latency)

**When to add mTLS:**
- **Restricted data workloads:** High-sensitivity services (payment processing, PII) may require mTLS
- **Compliance requirement:** If auditor requires zero-trust networking (encrypt all service-to-service traffic)
- **Cross-cluster:** If services span multiple clusters (mTLS = secure cross-cluster communication)

**Verdict:** **Optional initially.** Document as future enhancement for Restricted data workloads.

---

#### Option 2: Service Mesh (Istio, Linkerd)

**Pros:**
- ✅ **Automatic mTLS:** All service-to-service traffic encrypted (sidecar proxies handle certs)
- ✅ **Zero-trust:** Verify identity on every request (no implicit trust within VPC)
- ✅ **Traffic management:** Retries, circuit breakers, traffic splitting

**Cons:**
- ❌ **Complexity:** Envoy sidecars (resource overhead, latency), certificate management, CRDs
- ❌ **Operational burden:** Team must learn service mesh (debugging, upgrades, configuration)
- ❌ **Cost:** Sidecar per pod = 10-20% more CPU/memory

**Verdict:** Use service mesh only if **mTLS is mandatory** or **advanced traffic management** is needed. Financial services often **don't require mTLS for internal traffic** (VPC is trusted boundary, NetworkPolicies enforce access control).

---

## Rationale

**Why this security architecture wins:**

1. **Defense-in-depth:** Multiple layers (IAM, PSA, NetworkPolicies, encryption, audit logging) = no single point of failure. If one layer breached, others contain damage.

2. **Compliance-first:**
   - **PCI-DSS:** Encryption (KMS CMK), access control (Pod Identity least privilege), network segmentation (NetworkPolicies), audit logging (CloudTrail, EKS audit logs)
   - **SOC2:** Change management (GitOps immutable), incident response (observability + audit logs), access control (RBAC + IAM)
   - **ISO 27001:** Asset inventory (K8s labels), cryptographic controls (KMS), risk assessment (PSA + Kyverno)

3. **Least privilege:** Pod Identity scopes IAM per workload (vs node role shared by all pods). Kyverno enforces resource quotas, image sources, security contexts.

4. **GitOps-native:** ESO = secrets in Git as `ExternalSecret` CRDs (no plaintext), Kyverno = policies in Git (version-controlled, auditable).

5. **Operational simplicity:** Pod Identity (simpler than IRSA), Kyverno (easier than OPA), PSA (built-in, no external dependency) = lower operational burden vs complex alternatives (IRSA + Gatekeeper + service mesh).

6. **Audit-ready:** CloudTrail logs all AWS API calls (IAM, Secrets Manager, KMS), EKS audit logs all K8s API requests, OpenSearch indexes all logs for SIEM integration.

---

## Consequences

### Positive

- ✅ **Compliance-ready:** PCI-DSS, SOC2, ISO 27001, MAS TRM controls mapped and implemented
- ✅ **Defense-in-depth:** IAM + PSA + NetworkPolicies + encryption + audit logging
- ✅ **Least privilege:** Pod Identity per workload, Kyverno enforces quotas and policies
- ✅ **Secrets never in Git:** ESO syncs from Secrets Manager, KMS CMK encrypted
- ✅ **Operational simplicity:** Pod Identity (vs IRSA), Kyverno (vs OPA), PSA (built-in)
- ✅ **Audit trail:** CloudTrail, EKS audit logs, OpenSearch SIEM integration

### Negative

- ❌ **mTLS not enforced:** Service-to-service traffic not encrypted (future enhancement for Restricted data workloads)
- ❌ **Secrets in etcd:** ESO-synced secrets stored in etcd (encrypted with KMS, but present) — use CSI Driver if unacceptable
- ❌ **Operational learning curve:** Team must learn Pod Identity, Kyverno, PSA

### Mitigations

- **mTLS:** Document as optional, implement for Restricted data workloads if needed (service mesh or app-level)
- **Secrets in etcd:** Acceptable for most workloads (KMS-encrypted). Use CSI Driver for ultra-high-security secrets.
- **Learning curve:** Provide runbooks, Terraform modules, Kyverno policy templates. Pod Identity is simpler than IRSA (reduces learning burden).

---

## Security Controls Mapping

### PCI-DSS v4.0

| Requirement | Control | Implementation |
|-------------|---------|----------------|
| **2.2 Secure configurations** | Harden systems | PSA `restricted` mode (no privileged containers, drop capabilities) |
| **3.5 Encryption key management** | Protect encryption keys | KMS CMK (audit logged, access controlled, annual rotation) |
| **7.1 Access control** | Limit access by business need-to-know | Pod Identity (least privilege per workload), RBAC (namespace-scoped) |
| **8.1 Authentication** | Unique user IDs | IAM users (no shared credentials), MFA enforced |
| **10.1 Audit logging** | Log all access to cardholder data | EKS audit logs, CloudTrail, OpenSearch (90-day retention) |
| **11.3 Network segmentation** | Segment cardholder data environment | NetworkPolicies (default deny ingress), Security Groups |
| **12.3 Risk assessment** | Annual risk assessment | Kyverno audit reports, CIS EKS Benchmark scan |

### SOC2 Type II

| Control | Implementation |
|---------|----------------|
| **CC6.1 Logical access** | RBAC + IAM, MFA, least privilege |
| **CC6.6 Encryption** | KMS CMK (etcd, EBS, Secrets Manager, logs) |
| **CC7.2 System monitoring** | CloudWatch, Datadog, OpenSearch (audit logs) |
| **CC8.1 Change management** | GitOps (immutable infrastructure, PR approvals) |
| **CC9.1 Risk assessment** | PSA audit mode, Kyverno reports, CIS scan |

### ISO 27001

| Control | Implementation |
|---------|----------------|
| **A.9 Access control** | Pod Identity, RBAC, MFA |
| **A.10 Cryptography** | KMS CMK (all data at rest), TLS (in transit) |
| **A.12 Operations security** | Kyverno policies, PSA, image scanning |
| **A.18 Compliance** | Audit logs (CloudTrail, EKS, OpenSearch) |

---

## Implementation Checklist

### IAM & Access Control
- [ ] Enable Pod Identity on EKS cluster
- [ ] Create Pod Identity roles per workload (least privilege)
- [ ] Remove AWS permissions from node IAM role (only EC2, ECR pull, CloudWatch logs)
- [ ] Enable EKS access entries (API mode, no aws-auth ConfigMap)
- [ ] Configure RBAC (namespace-scoped roles, no cluster-admin for tenants)
- [ ] Enable MFA for platform team IAM users

### Pod Security
- [ ] Enable PSA `restricted` for tenant namespaces (Kyverno generates on namespace creation)
- [ ] Enable PSA `baseline` for platform namespaces (karpenter, monitoring, argocd)
- [ ] Deploy Kyverno (Helm chart via ArgoCD)
- [ ] Create Kyverno policies:
  - [ ] Block `latest` image tag
  - [ ] Require resource requests/limits
  - [ ] Enforce label schema (`app.kubernetes.io/*`, `team`, `cost-center`)
  - [ ] Block privileged containers (duplicate PSA for defense-in-depth)
  - [ ] Inject proxy env vars
  - [ ] Generate RBAC, ResourceQuota, LimitRange, NetworkPolicy on namespace creation

### Secrets & Encryption
- [ ] Create KMS CMK for EKS etcd encryption
- [ ] Create KMS CMK for EBS volumes
- [ ] Enable EKS secrets encryption (KMS CMK)
- [ ] Deploy External Secrets Operator (Helm chart via ArgoCD)
- [ ] Create ESO `SecretStore` per tenant namespace (Pod Identity role scoped to `/eks/tenants/<team>/`)
- [ ] Migrate secrets to Secrets Manager (never commit to Git)
- [ ] Enable Secrets Manager rotation (30-day)
- [ ] Enable KMS key rotation (annual, automatic)

### Network Security
- [ ] Deploy worker nodes in private subnets (no public IPs)
- [ ] Create VPC endpoints (S3, ECR, Secrets Manager, STS, CloudWatch Logs)
- [ ] Configure Security Groups (worker node SG, ALB SG, RDS SG)
- [ ] Deploy Calico (Helm chart via ArgoCD)
- [ ] Create default NetworkPolicies (Kyverno generates on namespace creation):
  - [ ] Default deny ingress
  - [ ] Allow from same namespace
  - [ ] Allow from ingress controller
  - [ ] Allow DNS (kube-dns)

### Audit & Monitoring
- [ ] Enable EKS control plane logging (API server, audit, authenticator)
- [ ] Create CloudWatch log groups (KMS-encrypted, 30-day retention)
- [ ] Configure VPC Flow Logs (CloudWatch, 30-day retention)
- [ ] Deploy Fluent Bit (forward logs to CloudWatch + OpenSearch)
- [ ] Configure OpenSearch (KMS-encrypted, 90-day retention for audit logs)
- [ ] Set up CloudTrail (log all IAM, KMS, Secrets Manager API calls)
- [ ] Configure SIEM integration (OpenSearch → Splunk/QRadar)
- [ ] Create security alerts (failed auth >5/min, privileged pod creation, secret access)

---

## Research Sources

- [EKS Security Best Practices](https://aws.github.io/aws-eks-best-practices/security/docs/)
- [Pod Identity Documentation](https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html)
- [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/)
- [Kyverno Documentation](https://kyverno.io/docs/v1.18/)
- [External Secrets Operator](https://external-secrets.io/v2.6.0/)
- [PCI-DSS v4.0](https://www.pcisecuritystandards.org/)
- [CIS EKS Benchmark](https://www.cisecurity.org/benchmark/kubernetes)

---

## Related ADRs

- ADR-001: Deployment Model (EKS Standard enables full security control)
- ADR-003: Networking Model (NetworkPolicies, Security Groups)
- ADR-004: Addon Management (Kyverno, ESO managed via ArgoCD)
- ADR-007: Multi-Tenancy (PSA, Kyverno isolation)

---

**Status:** ✅ Accepted  
**Last Updated:** 2026-06-08
