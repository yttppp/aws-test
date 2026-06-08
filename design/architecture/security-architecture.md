# Security Architecture: Financial Services EKS Platform

## Document Metadata

| Field | Value |
|-------|-------|
| **Project** | financial-services-eks-platform |
| **Version** | 1.0 |
| **Last Updated** | 2026-06-08 |
| **Status** | Design - Stage 2 |
| **Authors** | APEX EKS Design Agent |
| **Reviewers** | Security Team, Compliance Officer |

---

## Executive Summary

This document defines the security architecture for the financial-services-eks-platform, implementing **defense-in-depth** security controls aligned with PCI-DSS v4.0, SOC2 Type II, ISO 27001, and MAS Technology Risk Management guidelines.

**Security posture:**
- **Zero-trust networking:** Private-by-default, VPC endpoints, NetworkPolicies, no implicit trust
- **Least privilege IAM:** Pod Identity scoped per workload, no shared credentials, RBAC namespace-scoped
- **Comprehensive encryption:** KMS CMK for all data at rest (etcd, EBS, Secrets Manager, logs), TLS for data in transit
- **Policy enforcement:** Pod Security Admission (PSA) `restricted` mode, Kyverno admission control
- **Audit logging:** All API requests (EKS audit logs), authentication events (CloudTrail), secret access (Secrets Manager logs)
- **Multi-layered isolation:** Namespace-scoped RBAC, NetworkPolicies, ResourceQuotas, optional dedicated node pools for Restricted data

---

## 1. Defense-in-Depth Layers

```mermaid
graph TB
    subgraph "Layer 1: Perimeter Security"
        WAF[AWS WAF<br/>OWASP Top 10 Rules]
        ALB[Application Load Balancer<br/>TLS Termination]
        SG_ALB[Security Group<br/>Allow 443 from Internet]
    end
    
    subgraph "Layer 2: Network Security"
        VPC[Private Subnets<br/>No Public IPs]
        NATGW[NAT Gateway<br/>Controlled Egress]
        VPE[VPC Endpoints<br/>S3, ECR, Secrets Mgr]
        SG_NODE[Security Group<br/>Worker Nodes]
        NETPOL[NetworkPolicies<br/>Calico]
    end
    
    subgraph "Layer 3: Identity & Access"
        PODID[Pod Identity<br/>Least Privilege IAM]
        RBAC[Kubernetes RBAC<br/>Namespace-Scoped]
        MFA[MFA Enforced<br/>Platform Team]
    end
    
    subgraph "Layer 4: Pod Security"
        PSA[Pod Security Admission<br/>Restricted Mode]
        KYVE[Kyverno Policies<br/>Admission Control]
        SECCTX[Security Context<br/>Non-Root, Drop Caps]
    end
    
    subgraph "Layer 5: Data Protection"
        KMS[KMS CMK<br/>Encryption at Rest]
        ESO[External Secrets Operator<br/>No Plaintext in Git]
        TLS[TLS Everywhere<br/>ALB, Control Plane]
    end
    
    subgraph "Layer 6: Audit & Monitoring"
        AUDIT[EKS Audit Logs<br/>All API Requests]
        CT[CloudTrail<br/>AWS API Calls]
        OS[OpenSearch<br/>Security Analytics]
    end
    
    WAF --> ALB
    ALB --> SG_ALB
    SG_ALB --> VPC
    VPC --> NATGW
    VPC --> VPE
    VPC --> SG_NODE
    SG_NODE --> NETPOL
    NETPOL --> PODID
    PODID --> RBAC
    RBAC --> PSA
    PSA --> KYVE
    KYVE --> SECCTX
    SECCTX --> KMS
    KMS --> ESO
    ESO --> TLS
    TLS --> AUDIT
    AUDIT --> CT
    CT --> OS
    
    style WAF fill:#FF6B6B
    style PSA fill:#4ECDC4
    style KMS fill:#45B7D1
    style AUDIT fill:#96CEB4
```

---

## 2. Network Security

### 2.1 Network Topology

**Private-by-default:**
- Worker nodes in **private subnets** (10.100.32.0/19, 10.100.64.0/19, 10.100.96.0/19)
- No public IPs assigned to nodes
- Outbound internet via **NAT Gateway** (3× for HA, one per AZ)
- AWS service access via **VPC endpoints** (S3, ECR, Secrets Manager, STS, CloudWatch)

**Public access limited to:**
- **Application Load Balancer** (internet-facing, public subnets)
- **Bastion host** (optional, SSH access for break-glass scenarios, MFA-protected)

### 2.2 Security Groups

| Security Group | Inbound Rules | Outbound Rules |
|---------------|---------------|----------------|
| **ALB SG** | 443 from 0.0.0.0/0 (HTTPS) | All to Worker Node SG (NodePort range 30000-32767) |
| **Worker Node SG** | All from Worker Node SG (pod-to-pod)<br/>443 from Control Plane SG (kubelet)<br/>NodePort range from ALB SG | All (controlled by NetworkPolicies at pod level) |
| **Control Plane SG** | 443 from Worker Node SG (API server) | 443 to Worker Node SG (webhook callbacks) |
| **RDS SG** | 5432/3306 from Worker Node SG only | None |
| **ElastiCache SG** | 6379 from Worker Node SG only | None |
| **OpenSearch SG** | 443 from Worker Node SG only | None |

**Principle:** Security Groups = coarse-grained (AWS resource level), NetworkPolicies = fine-grained (pod level).

### 2.3 NetworkPolicies (Calico)

**Default deny ingress (auto-generated per namespace):**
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
```

**Allow from same namespace:**
```yaml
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
    - podSelector: {}  # Any pod in same namespace
```

**Allow from ingress controller:**
```yaml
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
```

**Allow DNS:**
```yaml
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

**Compliance note:** PCI-DSS Requirement 1.2.1 (network segmentation for cardholder data environment) = NetworkPolicies enforce namespace isolation.

### 2.4 VPC Flow Logs

**Enabled for:**
- VPC-level flow logs → CloudWatch (30-day retention, KMS-encrypted)
- Captures: source IP, destination IP, port, protocol, accept/reject

**Use cases:**
- Security incident investigation (who accessed what, when)
- Compliance audit trail (demonstrate network segmentation)
- Anomaly detection (unusual traffic patterns, port scanning)

---

## 3. Identity & Access Management (IAM)

### 3.1 Pod Identity (EKS-Native IAM for Pods)

**Architecture:**

```mermaid
sequenceDiagram
    participant POD as Pod (payment-api)
    participant AGENT as EKS Pod Identity Agent<br/>(DaemonSet)
    participant STS as AWS STS
    participant SM as Secrets Manager
    
    POD->>AGENT: AWS API call (GET secret)
    AGENT->>STS: AssumeRole (pod-identity-role)
    STS->>AGENT: Temporary credentials<br/>(session tags: namespace, serviceaccount)
    AGENT->>SM: GetSecretValue (with temp creds)
    SM->>AGENT: Secret value
    AGENT->>POD: Return secret
    
    Note over POD,SM: No OIDC tokens, no volume mounts<br/>Simpler than IRSA
```

**IAM role per workload (least privilege):**
```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "secretsmanager:GetSecretValue",
        "secretsmanager:DescribeSecret"
      ],
      "Resource": "arn:aws:secretsmanager:ap-southeast-1:123456789012:secret:/eks/tenants/payments/*"
    }
  ]
}
```

**Trust policy (Pod Identity):**
```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Service": "pods.eks.amazonaws.com"
      },
      "Action": [
        "sts:AssumeRole",
        "sts:TagSession"
      ],
      "Condition": {
        "StringEquals": {
          "aws:SourceAccount": "123456789012"
        },
        "ArnEquals": {
          "aws:SourceArn": "arn:aws:eks:ap-southeast-1:123456789012:cluster/financial-services-eks-platform"
        }
      }
    }
  ]
}
```

**Session tags (CloudTrail visibility):**
- `eks:cluster-name`: financial-services-eks-platform
- `eks:namespace`: team-payments-prod
- `eks:serviceaccount`: payment-api-sa

**Compliance:** PCI-DSS Requirement 7 (restrict access by business need-to-know) = Pod Identity scopes IAM per workload.

### 3.2 Kubernetes RBAC

**Namespace-scoped roles:**

| Role | Permissions | Assigned To |
|------|-------------|-------------|
| **edit** | Read/write resources in namespace (Deployments, Services, ConfigMaps) | Application team developers (`team-payments-developers` AD group) |
| **view** | Read-only resources in namespace | Junior developers, QA team |
| **admin** | Full control in namespace (including RBAC) | Application team tech leads |

**Cluster-level roles (restricted):**

| Role | Permissions | Assigned To |
|------|-------------|-------------|
| **cluster-admin** | Full cluster control | Platform team only (MFA-protected, audit logged) |
| **cluster-viewer** | Read-only cluster resources | SRE team (troubleshooting, no write access) |

**Example RoleBinding (auto-generated by Kyverno):**
```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: team-edit
  namespace: team-payments-prod
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: edit
subjects:
- apiGroup: rbac.authorization.k8s.io
  kind: Group
  name: payments-developers  # AD group
```

**EKS Access Entries (API mode, no aws-auth ConfigMap):**
```hcl
# Terraform
resource "aws_eks_access_entry" "platform_admin" {
  cluster_name  = aws_eks_cluster.main.name
  principal_arn = "arn:aws:iam::123456789012:role/PlatformAdminRole"
  type          = "STANDARD"
  
  kubernetes_groups = ["system:masters"]  # cluster-admin
}

resource "aws_eks_access_entry" "app_team" {
  cluster_name  = aws_eks_cluster.main.name
  principal_arn = "arn:aws:iam::123456789012:role/PaymentsTeamRole"
  type          = "STANDARD"
  
  kubernetes_groups = []  # Namespace-scoped via RoleBinding
}
```

### 3.3 Node IAM Role (Minimal Permissions)

**Node role should NOT have application permissions.** Only infrastructure:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "ec2:DescribeInstances",
        "ec2:DescribeInstanceTypes",
        "ec2:DescribeLaunchTemplates",
        "ec2:DescribeVolumes"
      ],
      "Resource": "*"
    },
    {
      "Effect": "Allow",
      "Action": [
        "ecr:GetAuthorizationToken",
        "ecr:BatchCheckLayerAvailability",
        "ecr:GetDownloadUrlForLayer",
        "ecr:BatchGetImage"
      ],
      "Resource": "*"
    },
    {
      "Effect": "Allow",
      "Action": [
        "logs:CreateLogGroup",
        "logs:CreateLogStream",
        "logs:PutLogEvents"
      ],
      "Resource": "*"
    },
    {
      "Effect": "Allow",
      "Action": [
        "ssm:StartSession"
      ],
      "Resource": "*",
      "Condition": {
        "BoolIfExists": {
          "ssm:SessionDocumentAccessCheck": "true"
        }
      }
    }
  ]
}
```

**Anti-pattern:** Attaching Secrets Manager permissions to node role = any pod can access any secret. Use Pod Identity instead.

### 3.4 MFA Enforcement

**Platform team IAM users:**
- MFA required for console access (AWS Organizations SCP)
- MFA required for CLI access (aws sts get-session-token)
- Break-glass account (no MFA) stored in secure vault, audit logged

**Compliance:** SOC2 CC6.1 (logical access controls) = MFA for privileged access.

---

## 4. Pod Security

### 4.1 Pod Security Admission (PSA)

**Tenant namespaces (`team-*-prod`, `team-*-staging`):**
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

**PSA `restricted` mode enforces:**
- ❌ No privileged containers (`securityContext.privileged: false`)
- ❌ No host namespaces (`hostNetwork`, `hostPID`, `hostIPC: false`)
- ❌ No host path volumes (`volumes[].hostPath` not allowed)
- ❌ No capabilities except `NET_BIND_SERVICE` (if needed for port <1024)
- ✅ Must run as non-root user (`runAsNonRoot: true`)
- ✅ Must drop ALL capabilities (`securityContext.capabilities.drop: [ALL]`)
- ✅ Must set seccomp profile (`seccompProfile.type: RuntimeDefault`)
- ✅ Read-only root filesystem recommended (`readOnlyRootFilesystem: true`)

**Platform namespaces (`karpenter`, `monitoring`, `argocd`):**
```yaml
pod-security.kubernetes.io/enforce: baseline
```

**PSA `baseline` allows:**
- Some capabilities (e.g., `SYS_ADMIN` for CSI drivers)
- hostPath for specific use cases (observability agents need `/var/log`)
- hostNetwork for ingress controllers

**Compliance:** PCI-DSS Requirement 2.2 (secure configurations) = PSA restricted mode prevents privilege escalation.

### 4.2 Kyverno Policies

**Validation policies:**

**1. Block `latest` image tag:**
```yaml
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
        namespaces:
        - team-*
    validate:
      message: "Using 'latest' tag is not allowed. Specify explicit version."
      pattern:
        spec:
          containers:
          - image: "!*:latest | !*@latest"
```

**2. Require resource requests/limits:**
```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: require-resources
spec:
  validationFailureAction: Enforce
  rules:
  - name: check-resources
    match:
      resources:
        kinds:
        - Pod
        namespaces:
        - team-*
    validate:
      message: "CPU and memory requests/limits are required"
      pattern:
        spec:
          containers:
          - resources:
              requests:
                memory: "?*"
                cpu: "?*"
              limits:
                memory: "?*"
                cpu: "?*"
```

**3. Enforce label schema:**
```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: require-labels
spec:
  validationFailureAction: Enforce
  rules:
  - name: check-labels
    match:
      resources:
        kinds:
        - Pod
        namespaces:
        - team-*
    validate:
      message: "Required labels missing: app.kubernetes.io/name, team, cost-center"
      pattern:
        metadata:
          labels:
            app.kubernetes.io/name: "?*"
            team: "?*"
            cost-center: "?*"
```

**4. Block privileged containers (duplicate PSA for defense-in-depth):**
```yaml
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: disallow-privileged
spec:
  validationFailureAction: Enforce
  rules:
  - name: check-privileged
    match:
      resources:
        kinds:
        - Pod
        namespaces:
        - team-*
    validate:
      message: "Privileged containers are not allowed"
      pattern:
        spec:
          containers:
          - =(securityContext):
              =(privileged): false
```

**Mutation policies:**

**5. Inject proxy environment variables:**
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
        - team-*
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

**Generation policies:**

**6. Auto-create NetworkPolicy when namespace created:**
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

---

## 5. Secrets Management

### 5.1 External Secrets Operator (ESO)

**Architecture:**

```mermaid
graph LR
    GIT[Git Repository<br/>ExternalSecret CRD]
    ARGOCD[ArgoCD<br/>GitOps Sync]
    ESO[External Secrets Operator<br/>Pod Identity IAM Role]
    SM[AWS Secrets Manager<br/>KMS-Encrypted]
    K8S[Kubernetes Secret<br/>Synced from SM]
    POD[Application Pod<br/>Mounts Secret]
    
    GIT --> ARGOCD
    ARGOCD --> ESO
    ESO -->|GetSecretValue| SM
    SM -->|Decrypt with KMS| ESO
    ESO -->|Create/Update| K8S
    K8S -->|Mount as Volume/Env| POD
    
    style GIT fill:#E1F5FE
    style SM fill:#FF9900
    style K8S fill:#326CE5
```

**ExternalSecret CRD (in Git, no plaintext):**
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

**Secrets Manager (KMS-encrypted, rotation enabled):**
```bash
# Create secret
aws secretsmanager create-secret \
  --name /eks/tenants/payments/db-password \
  --secret-string "$(openssl rand -base64 32)" \
  --kms-key-id arn:aws:kms:ap-southeast-1:123456789012:key/abc123

# Enable rotation (30 days)
aws secretsmanager rotate-secret \
  --secret-id /eks/tenants/payments/db-password \
  --rotation-lambda-arn arn:aws:lambda:ap-southeast-1:123456789012:function:SecretsManagerRotation \
  --rotation-rules AutomaticallyAfterDays=30
```

**Pod consumes secret (standard K8s pattern):**
```yaml
apiVersion: v1
kind: Pod
metadata:
  name: payment-api
  namespace: team-payments-prod
spec:
  containers:
  - name: payment-api
    image: ecr.../payment-api:v1.2.3
    env:
    - name: DB_PASSWORD
      valueFrom:
        secretKeyRef:
          name: db-password
          key: password
```

**Compliance:**
- **PCI-DSS Requirement 8.3:** Secrets not stored in Git (only `ExternalSecret` CRD, no plaintext)
- **PCI-DSS Requirement 3.5:** Encryption keys managed via KMS (auditable, rotatable)
- **SOC2 CC6.1:** Secrets access logged (Secrets Manager CloudTrail logs, ESO sync events)

### 5.2 Break-Glass Access (Emergency)

**Scenario:** ESO down, urgent need to access secret (incident response).

**Process:**
1. Platform admin assumes break-glass IAM role (MFA required)
2. Access Secrets Manager directly (CloudTrail logged)
3. Retrieve secret, provide to on-call engineer (via secure channel, not Slack)
4. Incident postmortem: Why ESO failed? Fix root cause, rotate secret after incident.

**IAM policy (break-glass role):**
```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "secretsmanager:GetSecretValue",
        "secretsmanager:DescribeSecret"
      ],
      "Resource": "*",
      "Condition": {
        "StringEquals": {
          "aws:MultiFactorAuthPresent": "true"
        }
      }
    },
    {
      "Effect": "Allow",
      "Action": [
        "kms:Decrypt"
      ],
      "Resource": "arn:aws:kms:ap-southeast-1:123456789012:key/*",
      "Condition": {
        "StringEquals": {
          "kms:ViaService": "secretsmanager.ap-southeast-1.amazonaws.com"
        }
      }
    }
  ]
}
```

---

## 6. Encryption

### 6.1 Encryption at Rest

| Component | Encryption Method | Key Management |
|-----------|------------------|----------------|
| **EKS etcd** | KMS CMK | `alias/eks-etcd-financial-services` |
| **EBS volumes** (node + PVC) | KMS CMK | `alias/ebs-financial-services` |
| **ECR** | KMS encryption | `alias/ecr-financial-services` |
| **Secrets Manager** | KMS CMK | `alias/secrets-manager-financial-services` |
| **CloudWatch Logs** | KMS CMK | `alias/cloudwatch-logs-financial-services` |
| **OpenSearch** | KMS encryption at rest | `alias/opensearch-financial-services` |
| **S3** (Velero backups) | KMS CMK | `alias/s3-velero-financial-services` |
| **RDS / Aurora** | KMS encryption | `alias/rds-financial-services` |

**KMS key policy (least privilege):**
```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "Enable IAM User Permissions",
      "Effect": "Allow",
      "Principal": {
        "AWS": "arn:aws:iam::123456789012:root"
      },
      "Action": "kms:*",
      "Resource": "*"
    },
    {
      "Sid": "Allow EKS to use the key",
      "Effect": "Allow",
      "Principal": {
        "Service": "eks.amazonaws.com"
      },
      "Action": [
        "kms:Decrypt",
        "kms:DescribeKey"
      ],
      "Resource": "*",
      "Condition": {
        "StringEquals": {
          "kms:ViaService": "eks.ap-southeast-1.amazonaws.com"
        }
      }
    },
    {
      "Sid": "Allow worker nodes to use the key",
      "Effect": "Allow",
      "Principal": {
        "AWS": "arn:aws:iam::123456789012:role/EKSNodeRole"
      },
      "Action": [
        "kms:Decrypt",
        "kms:DescribeKey"
      ],
      "Resource": "*"
    }
  ]
}
```

**Key rotation:**
- **Automatic rotation:** Enabled (annual, AWS-managed)
- **Manual rotation:** Available for emergency key compromise

**Compliance:** PCI-DSS Requirement 3.5 (encryption key management) = KMS CMK with audit logging (CloudTrail), access control (IAM + key policy), rotation (annual).

### 6.2 Encryption in Transit

| Layer | Encryption | Certificate Management |
|-------|-----------|----------------------|
| **Internet → ALB** | TLS 1.2+ | ACM (auto-renewal) |
| **ALB → Pod** | HTTP (within VPC, not internet-routable) | N/A |
| **Pod → Control Plane API** | TLS (EKS-managed) | EKS-managed certificates |
| **Pod → AWS services** | HTTPS (VPC endpoints support TLS) | AWS-managed certificates |
| **Pod → RDS** | TLS (enforced via RDS parameter group) | RDS-managed certificates |
| **Pod → ElastiCache** | In-transit encryption + AUTH token | ElastiCache-managed |
| **Pod → Pod** | Plaintext (within VPC, NetworkPolicies enforce access control) | N/A (mTLS optional via service mesh) |

**ALB TLS policy (strong ciphers only):**
```
ELBSecurityPolicy-TLS13-1-2-2021-06
- TLS 1.3 (preferred)
- TLS 1.2 (fallback)
- No SSLv3, TLS 1.0, TLS 1.1 (deprecated, insecure)
```

**mTLS (optional for Restricted data workloads):**

If service mesh (Istio, Linkerd) deployed:
- **Automatic mTLS:** All pod-to-pod traffic encrypted (sidecar proxies handle TLS)
- **Certificate management:** Service mesh control plane issues short-lived certificates (1-hour TTL)
- **Zero-trust:** Verify identity on every request (no implicit trust within VPC)

**When to enable mTLS:**
- Compliance requirement: Zero-trust networking mandated by auditor
- Restricted data workloads: Payment processing services handling card data
- Cross-cluster: Services spanning multiple clusters (mTLS provides secure cross-cluster communication)

**Compliance:** PCI-DSS Requirement 4.1 (encryption in transit for cardholder data) = TLS at ALB, mTLS optional for internal services.

---

## 7. Audit Logging & Monitoring

### 7.1 EKS Control Plane Logs

**Enabled log types:**
- **API server:** All API requests (who, what, when, result)
- **Audit:** Detailed audit trail (request/response payloads at Metadata level)
- **Authenticator:** IAM authentication events
- **Controller manager:** Control plane component activity
- **Scheduler:** Pod scheduling decisions

**Destination:** CloudWatch Logs `/aws/eks/financial-services-eks-platform/cluster` (KMS-encrypted, 30-day retention)

**Example audit log entry:**
```json
{
  "kind": "Event",
  "apiVersion": "audit.k8s.io/v1",
  "level": "Metadata",
  "auditID": "abc123",
  "stage": "ResponseComplete",
  "requestURI": "/api/v1/namespaces/team-payments-prod/secrets/db-password",
  "verb": "get",
  "user": {
    "username": "system:serviceaccount:team-payments-prod:payment-api-sa",
    "uid": "def456",
    "groups": ["system:serviceaccounts", "system:authenticated"]
  },
  "sourceIPs": ["10.100.45.23"],
  "userAgent": "kubectl/v1.37.0",
  "objectRef": {
    "resource": "secrets",
    "namespace": "team-payments-prod",
    "name": "db-password",
    "apiVersion": "v1"
  },
  "responseStatus": {
    "metadata": {},
    "code": 200
  },
  "requestReceivedTimestamp": "2026-06-08T03:15:42.123456Z",
  "stageTimestamp": "2026-06-08T03:15:42.234567Z"
}
```

**Use cases:**
- **Security incident investigation:** Who accessed which secret? Who deleted the Deployment?
- **Compliance audit:** Demonstrate access control (RBAC), change tracking (who made change, when)
- **Troubleshooting:** Why did API request fail? (responseStatus.code, responseStatus.message)

### 7.2 CloudTrail (AWS API Logging)

**Enabled for:**
- All AWS API calls (IAM, KMS, Secrets Manager, EC2, EKS, RDS, S3)
- Multi-region trail (captures all regions, not just ap-southeast-1)
- Log file integrity validation (detect tampering)

**Destination:** S3 bucket `financial-services-cloudtrail-logs` (KMS-encrypted, versioning enabled, 90-day retention → Glacier Deep Archive)

**Example CloudTrail event (Secrets Manager access):**
```json
{
  "eventVersion": "1.08",
  "userIdentity": {
    "type": "AssumedRole",
    "principalId": "AROAEXAMPLE:eks-pod-identity-agent",
    "arn": "arn:aws:sts::123456789012:assumed-role/PaymentAPIPodIdentityRole/eks-pod-identity-agent",
    "accountId": "123456789012",
    "accessKeyId": "ASIAEXAMPLE",
    "sessionContext": {
      "sessionIssuer": {
        "type": "Role",
        "principalId": "AROAEXAMPLE",
        "arn": "arn:aws:iam::123456789012:role/PaymentAPIPodIdentityRole"
      },
      "attributes": {
        "creationDate": "2026-06-08T03:15:30Z",
        "mfaAuthenticated": "false"
      },
      "sessionTags": [
        {
          "key": "eks:cluster-name",
          "value": "financial-services-eks-platform"
        },
        {
          "key": "eks:namespace",
          "value": "team-payments-prod"
        },
        {
          "key": "eks:serviceaccount",
          "value": "payment-api-sa"
        }
      ]
    }
  },
  "eventTime": "2026-06-08T03:15:42Z",
  "eventSource": "secretsmanager.amazonaws.com",
  "eventName": "GetSecretValue",
  "awsRegion": "ap-southeast-1",
  "sourceIPAddress": "10.100.45.23",
  "requestParameters": {
    "secretId": "/eks/tenants/payments/db-password"
  },
  "responseElements": null,
  "requestID": "abc123-def456",
  "eventID": "ghi789",
  "readOnly": true,
  "resources": [
    {
      "accountId": "123456789012",
      "type": "AWS::SecretsManager::Secret",
      "ARN": "arn:aws:secretsmanager:ap-southeast-1:123456789012:secret:/eks/tenants/payments/db-password"
    }
  ],
  "eventType": "AwsApiCall",
  "managementEvent": true,
  "recipientAccountId": "123456789012"
}
```

**Session tags (Pod Identity):** Enable filtering by namespace/serviceaccount in CloudTrail Insights (e.g., "show all Secrets Manager access from team-payments-prod namespace").

### 7.3 OpenSearch (Security Analytics)

**Purpose:** Centralized security event correlation, SIEM integration

**Ingestion:**
- EKS audit logs (via Fluent Bit) → OpenSearch `eks-audit-*` index
- VPC Flow Logs (via Fluent Bit) → OpenSearch `vpc-flow-*` index
- Security Group changes (CloudTrail → Lambda → OpenSearch) → `aws-security-*` index

**Retention:** 90 days (compliance requirement, longer than CloudWatch 30-day baseline)

**Use cases:**
- **Failed authentication attempts:** Query for `responseStatus.code: 401` in EKS audit logs (detect brute-force attacks)
- **Privileged pod creation:** Alert on `verb: create` + `objectRef.resource: pods` + `securityContext.privileged: true`
- **Secrets access anomaly:** Detect unusual Secrets Manager access patterns (e.g., payment-api suddenly accessing fraud-detection secrets)
- **Network policy violations:** Query VPC Flow Logs for denied traffic (unexpected source/destination)

**Sample OpenSearch alert (failed auth >5/min):**
```json
{
  "name": "High Failed Authentication Rate",
  "type": "monitor",
  "monitor_type": "query_level_monitor",
  "enabled": true,
  "schedule": {
    "period": {
      "interval": 1,
      "unit": "MINUTES"
    }
  },
  "inputs": [{
    "search": {
      "indices": ["eks-audit-*"],
      "query": {
        "bool": {
          "filter": [
            { "range": { "@timestamp": { "gte": "now-1m" }}},
            { "term": { "responseStatus.code": 401 }}
          ]
        }
      }
    }
  }],
  "triggers": [{
    "name": "High failed auth",
    "severity": "1",
    "condition": {
      "script": {
        "source": "ctx.results[0].hits.total.value > 5"
      }
    },
    "actions": [{
      "name": "PagerDuty alert",
      "destination_id": "pagerduty-security-oncall"
    }]
  }]
}
```

---

## 8. Compliance Controls Mapping

### 8.1 PCI-DSS v4.0

| Requirement | Control | Implementation |
|-------------|---------|----------------|
| **1.2.1** Network segmentation | NetworkPolicies (default deny ingress), Security Groups |
| **2.2** Secure configurations | PSA `restricted` mode, Kyverno policies (no privileged containers, drop capabilities) |
| **3.5** Encryption key management | KMS CMK (audit logged, access controlled, annual rotation) |
| **4.1** Encryption in transit | TLS at ALB (ACM certificates, TLS 1.2+), optional mTLS for internal services |
| **7.1** Access control | Pod Identity (least privilege per workload), RBAC (namespace-scoped), MFA (platform team) |
| **8.3** Unique IDs, no shared credentials | Pod Identity (no shared IAM credentials), RBAC (individual user accounts) |
| **10.1** Audit logging | EKS audit logs, CloudTrail, VPC Flow Logs (30-90 day retention, OpenSearch SIEM) |
| **12.3** Risk assessment | Kyverno audit reports, CIS EKS Benchmark scan (quarterly) |

### 8.2 SOC2 Type II

| Control | Implementation |
|---------|----------------|
| **CC6.1** Logical access | RBAC + IAM, MFA, least privilege, access reviews (quarterly) |
| **CC6.6** Encryption** | KMS CMK (etcd, EBS, Secrets Manager, logs), TLS (ALB, control plane) |
| **CC7.2** System monitoring | CloudWatch, Datadog, OpenSearch (audit logs), PagerDuty alerts |
| **CC8.1** Change management | GitOps (immutable infrastructure, PR approvals), EKS upgrade runbooks (tested in staging) |
| **CC9.1** Risk assessment | PSA audit mode, Kyverno reports, CIS scan, quarterly DR drills |

### 8.3 ISO 27001

| Control | Implementation |
|---------|----------------|
| **A.9** Access control | Pod Identity, RBAC, MFA, access entries (API mode) |
| **A.10** Cryptography | KMS CMK (all data at rest), TLS (in transit), key rotation (annual) |
| **A.12** Operations security | Kyverno policies, PSA, image scanning (Harbor, ECR), patch management (Karpenter drift) |
| **A.18** Compliance | Audit logs (CloudTrail, EKS, OpenSearch), control mapping docs, incident response plan |

### 8.4 MAS Technology Risk Management (Singapore)

| Guideline | Implementation |
|-----------|----------------|
| **Cyber resilience** | Defense-in-depth (6 layers), NetworkPolicies, PSA, Kyverno, audit logging |
| **BC/DR** | Velero backups (hourly, 30d retention), RDS snapshots (daily), pilot light option documented |
| **Security testing** | Quarterly CIS EKS Benchmark scan, annual penetration testing, DR drills (quarterly) |
| **Third-party risk** | EKS = AWS-managed (SOC2, ISO 27001 certified), addon compatibility validated before upgrade |

---

## 9. Security Testing & Validation

### 9.1 CIS EKS Benchmark

**Scan tool:** kube-bench (https://github.com/aquasecurity/kube-bench)

**Schedule:** Quarterly scan (automated via CI/CD)

**Remediation process:**
1. Run scan: `kubectl apply -f https://raw.githubusercontent.com/aquasecurity/kube-bench/main/job-eks.yaml`
2. Review findings: `kubectl logs -f job/kube-bench`
3. Triage: Critical (fix immediately), High (fix within 30 days), Medium (fix within 90 days), Low (document risk acceptance)
4. Remediate: Update EKS config, Kyverno policies, PSA enforcement
5. Re-scan: Verify findings resolved

**Example findings:**
- **[FAIL] 4.2.1** Ensure that the --anonymous-auth argument is set to false (kubelet config)
- **[WARN] 5.2.1** Minimize the admission of privileged containers (enforce PSA `restricted`)
- **[PASS] 5.4.1** Prefer using secrets as files over secrets as environment variables

### 9.2 Image Scanning

**Harbor (governance layer):**
- Trivy scanner (CVSS scoring)
- Policy: Block Critical CVEs (CVSS >= 9.0) from replicating to ECR
- Scan frequency: On push + daily rescan

**ECR (runtime registry):**
- Scan on push (native ECR scanning)
- Report findings to Security team Slack channel
- Policy: Block deployments if Critical CVEs found (admission webhook)

### 9.3 Penetration Testing

**Schedule:** Annual penetration test (external vendor)

**Scope:**
- External attack surface (ALB, public endpoints)
- Internal lateral movement (pod-to-pod, namespace-to-namespace)
- Privilege escalation (RBAC bypass, Pod Identity misconfiguration)
- Secrets exfiltration (Secrets Manager access, etcd encryption)

**Findings:** Documented in remediation tracker, high/critical findings fixed within 30 days.

---

## 10. Incident Response

### 10.1 Security Incident Playbook

**Severity levels:**

| Level | Definition | Response Time | Example |
|-------|------------|---------------|---------|
| **Critical (P1)** | Active breach, data exfiltration | <15 min | Unauthorized Secrets Manager access from unknown IP |
| **High (P2)** | Attempted breach, security control failure | <1 hour | Multiple failed authentication attempts (>50/min) |
| **Medium (P3)** | Policy violation, configuration drift | <4 hours | Pod running with privileged security context (PSA audit finding) |
| **Low (P4)** | Informational, potential risk | <24 hours | Outdated container image (Medium CVE, not Critical) |

**Incident response process:**

1. **Detect:** OpenSearch alert, Datadog anomaly detection, manual report
2. **Contain:** Isolate affected namespace (NetworkPolicy deny-all), scale down compromised workload
3. **Investigate:** EKS audit logs, CloudTrail, VPC Flow Logs, pod logs, memory dump
4. **Remediate:** Patch vulnerability, rotate credentials, deploy fix
5. **Recover:** Restore from Velero backup if needed, validate services healthy
6. **Post-mortem:** Document root cause, update runbooks, improve detection

**Example incident: Secrets exfiltration**

**Detection:** CloudTrail alert: Unusual Secrets Manager access from payment-api pod (accessing fraud-detection secrets, not authorized).

**Containment:**
```bash
# Isolate namespace
kubectl apply -f - <<EOF
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: emergency-lockdown
  namespace: team-payments-prod
spec:
  podSelector: {}
  policyTypes:
  - Ingress
  - Egress
EOF

# Scale down compromised pod
kubectl scale deployment payment-api -n team-payments-prod --replicas=0
```

**Investigation:**
- Review CloudTrail: Which secrets accessed? (list of secret ARNs)
- Review EKS audit logs: Which pod/serviceaccount? (`user.username: system:serviceaccount:team-payments-prod:payment-api-sa`)
- Review VPC Flow Logs: Any unusual outbound connections? (check for data exfiltration to external IPs)

**Remediation:**
- Revoke Pod Identity role (detach from serviceaccount)
- Rotate all secrets accessed (Secrets Manager rotation)
- Patch vulnerability in payment-api container image
- Deploy fixed version

**Recovery:**
- Remove lockdown NetworkPolicy
- Scale up payment-api (replicas=3)
- Validate services healthy

**Post-mortem:**
- Root cause: Container vulnerability allowed RCE, attacker used Pod Identity to access secrets
- Prevention: Enable image scanning policy (block Critical CVEs), implement mTLS (prevent lateral movement)

---

## Document Approval

| Role | Name | Date | Status |
|------|------|------|--------|
| **Security Architect** | APEX EKS Design Agent | 2026-06-08 | ✅ Draft Complete |
| **Platform Engineering Lead** | TBD | Pending | ⏳ Pending Review |
| **Compliance Officer** | TBD | Pending | ⏳ Pending Review |
| **CISO** | TBD | Pending | ⏳ Pending Sign-Off |

**Next stage:** Validation scoring (Stage 3-4)
