# Financial Services EKS Platform — Architecture Design

## Overview

This directory contains the **complete architecture design** for a production-grade, multi-tenant Amazon EKS platform serving a digital wallet and financial services ecosystem.

**Platform scale:** ~50 microservices, 500-1000 pods, 10 application teams (scaling to 20+)

**Compliance:** PCI-DSS v4.0, SOC2 Type II, ISO 27001, MAS Technology Risk Management

**Region:** ap-southeast-1 (Singapore), multi-AZ high availability

**Status:** ✅ Design complete, validated (Stage 3: 98/100, Stage 4: 97/100), ready for build

---

## Quick Navigation

### For Humans (Start Here)

| Document | Purpose | Read When |
|----------|---------|-----------|
| **[System Architecture](architecture/system-architecture.md)** | Complete platform architecture with diagrams, component specs, integration points | You want to understand the overall design |
| **[Security Architecture](architecture/security-architecture.md)** | Defense-in-depth security controls, IAM model, encryption, compliance mappings | You need security/compliance details |
| **[ADRs](architecture/architecture-decision-records/)** | 9 Architecture Decision Records covering all major technology choices | You want to understand WHY decisions were made |

### For Build Agents

| Document | Purpose |
|----------|---------|
| **[AGENTS.md](AGENTS.md)** | Machine-readable instructions for `eks-build` skill (Terraform generation) |

---

## Architecture Summary

### Core Decisions

| Decision Area | Choice | Rationale |
|--------------|--------|-----------|
| **Deployment Model** | EKS Standard | Full control for compliance (PCI-DSS, SOC2), not Auto Mode |
| **Compute** | Karpenter + optional MNG | Cost-optimized (20-30% savings), fast scaling (<60s) |
| **Networking** | VPC CNI Prefix Delegation, ALB ingress | Scales to 1000+ pods, WAF integration for compliance |
| **Addons** | ArgoCD + Terraform (Pattern 2a) | GitOps-native, self-healing, fast addon updates |
| **IAM** | Pod Identity | Simpler than IRSA, EKS-native, session tags for audit |
| **Security** | PSA `restricted`, Kyverno, ESO, KMS CMK | Defense-in-depth, compliance-ready |
| **Observability** | Hybrid (CloudWatch, Datadog, Prometheus, OpenSearch) | Cost-optimized, compliance logs retained |
| **Multi-Tenancy** | Medium isolation (quotas, PSA, Kyverno) | Scalable to 20+ teams, hard isolation option for Restricted data |
| **DR** | Backup/restore (Velero, RDS snapshots) | RTO <4hr, RPO <1hr, cost-effective baseline |
| **Upgrades** | In-place (6-month cadence) | Stable, cost-effective, AWS-supported |

### Key Features

✅ **Private-by-default networking** (worker nodes in private subnets, VPC endpoints, NAT Gateway)  
✅ **Comprehensive encryption** (KMS CMK for etcd, EBS, Secrets Manager, logs)  
✅ **Least privilege IAM** (Pod Identity per workload, RBAC namespace-scoped, no shared credentials)  
✅ **Automated tenant onboarding** (Kyverno generate policies, ArgoCD ApplicationSets)  
✅ **Cost optimization** (Karpenter consolidation + Spot = 20-30% savings, Kubecost chargeback)  
✅ **Compliance-ready** (PCI-DSS, SOC2, ISO 27001, MAS TRM controls mapped and implemented)

---

## Document Structure

```
design/
├── README.md                                # You are here
├── AGENTS.md                                # Machine-readable instructions for eks-build
├── architecture/
│   ├── system-architecture.md               # Complete platform architecture
│   ├── security-architecture.md             # Security controls and compliance
│   └── architecture-decision-records/
│       ├── ADR-001-deployment-model.md      # EKS Standard vs Auto Mode
│       ├── ADR-002-compute-strategy.md      # Karpenter vs MNG
│       ├── ADR-003-networking-model.md      # VPC CNI, ALB, NetworkPolicies
│       ├── ADR-004-addon-management-pattern.md  # ArgoCD + Terraform (Pattern 2a)
│       ├── ADR-005-security-posture.md      # IAM, PSA, Kyverno, encryption
│       ├── ADR-006-observability-stack.md   # Hybrid observability (logs, metrics, traces)
│       ├── ADR-007-multi-tenancy-isolation.md  # Medium isolation, automated onboarding
│       ├── ADR-008-disaster-recovery-strategy.md  # Backup/restore, pilot light option
│       └── ADR-009-upgrade-strategy.md      # In-place upgrades, 6-month cadence
├── diagrams/                                # (Stage 5: Rendered Mermaid diagrams as PNG)
├── appendices/
│   ├── input-assessment-analysis.md         # Stage 1: Requirements analysis
│   ├── architecture-integration-validation.md  # Stage 3: Validation (98/100)
│   └── iterations/
│       └── score-sheet-iteration-1.md       # Stage 4: Quality review (97/100)
```

---

## Key Highlights

### Security (25/25 in Stage 4 validation)

- **6-layer defense-in-depth:** Perimeter (WAF), network (private subnets, VPC endpoints), IAM (Pod Identity), pod security (PSA restricted), data protection (KMS CMK), audit (CloudTrail, OpenSearch)
- **Compliance controls:** Mapped to PCI-DSS, SOC2, ISO 27001, MAS TRM with specific requirement numbers
- **Zero plaintext secrets:** External Secrets Operator syncs from KMS-encrypted Secrets Manager
- **Audit trail:** EKS audit logs (30d), CloudTrail (90d), OpenSearch (90d), incident response playbook

### Cost Optimization (14/15 in Stage 4 validation)

- **Karpenter consolidation + Spot:** 20-30% savings vs MNG-only (bin-packing, Spot 80% of capacity)
- **VPC CNI Prefix Delegation:** 10x IP efficiency, scales to 2000+ pods without VPC redesign
- **Kubecost:** Per-namespace cost allocation, Spot savings visibility, chargeback reports
- **Future Graviton:** 20-30% additional savings when workloads migrate to ARM

### Reliability (20/20 in Stage 4 validation)

- **Multi-AZ HA:** 3 AZs, topology spread constraints, PDBs for critical services
- **DR baseline:** Velero hourly backups, RDS snapshots, RTO <4hr, RPO <1hr
- **Upgrade strategy:** In-place (6-month cadence), tested in staging first, rollback plan documented
- **Quarterly DR drills:** Provision secondary cluster, restore backups, measure actual RTO/RPO

---

## Validation Results

### Stage 3: Architecture Validation

| Dimension | Score | Status |
|-----------|-------|--------|
| Requirements Coverage | 25/25 | ✅ PASS |
| Component Integration | 20/20 | ✅ PASS |
| Service Limits | 14/15 | ✅ PASS |
| Technical Feasibility | 20/20 | ✅ PASS |
| Documentation Completeness | 19/20 | ✅ PASS |
| **TOTAL** | **98/100** | ✅ PASS (>= 85 required) |

**Finding:** All requirements have architectural solutions, all integrations validated, service limits assessed with mitigation strategies.

### Stage 4: Quality Review

| Dimension | Weight | Score | Status |
|-----------|--------|-------|--------|
| Architecture & Design | 30% | 29/30 | ✅ PASS |
| Security | 25% | 25/25 | ✅ PASS |
| Reliability & Operations | 20% | 20/20 | ✅ PASS |
| Cost & Scalability | 15% | 14/15 | ✅ PASS |
| Implementation Readiness | 10% | 9/10 | ✅ PASS |
| **TOTAL** | 100% | **97/100** | ✅ PASS (>= 90 required) |

**Finding:** Architecture is sound, well-documented, and implementation-ready. Security posture is comprehensive and compliance-aligned. Minor gaps identified are low-priority nice-to-haves.

---

## Next Steps

### For Platform Team (Implementation)

1. **Review this design** (system architecture, security architecture, ADRs)
2. **Run eks-build skill** to generate Terraform code (reads `AGENTS.md` for configuration)
3. **Provision infrastructure** (VPC, EKS cluster, Karpenter, ArgoCD)
4. **Onboard first tenant team** (test automated namespace provisioning)
5. **DR drill** (validate Velero backup/restore)

### For Security Team (Compliance Audit)

1. **Review security architecture** (`architecture/security-architecture.md` §8 Compliance Controls Mapping)
2. **Validate controls** (KMS encryption, audit logging, NetworkPolicies, PSA enforcement)
3. **CIS EKS Benchmark scan** (quarterly, kube-bench)
4. **Penetration testing** (annual, external vendor)

### For Finance Team (Cost Tracking)

1. **Kubecost dashboard** (per-namespace cost allocation)
2. **Chargeback reports** (monthly CSV export, labels: `team`, `cost-center`)
3. **Cost optimization reviews** (quarterly, VPA recommendations, Spot utilization)

---

## References

### External Documentation

- [EKS Best Practices Guide](https://aws.github.io/aws-eks-best-practices/)
- [Karpenter Documentation](https://karpenter.sh/docs/)
- [ArgoCD Documentation](https://argo-cd.readthedocs.io/)
- [Kyverno Documentation](https://kyverno.io/docs/)
- [PCI-DSS v4.0](https://www.pcisecuritystandards.org/)
- [CIS EKS Benchmark](https://www.cisecurity.org/benchmark/kubernetes)

### Internal Documentation

- APEX Workshop: `.claude/CLAUDE.md` (workshop tutor instructions)
- EKS Design Skill: `.claude/skills/eks-design/SKILL.md`
- EKS Build Skill: `.claude/skills/eks-build/SKILL.md`

---

## Contact

**Questions about this design?**

- Platform Architecture Team: #platform-architecture (Slack)
- Security Team: #security (Slack)
- On-call SRE: PagerDuty rotation

**Generated:** 2026-06-08  
**Design Agent:** APEX EKS Design Agent  
**Version:** 1.0  
**Status:** ✅ Ready for implementation
