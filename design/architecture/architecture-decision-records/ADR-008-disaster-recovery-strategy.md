# ADR-008: Disaster Recovery Strategy

| Status | Accepted |
|--------|----------|
| **Date** | 2026-06-08 |
| **Deciders** | Platform Architecture Team, Business Continuity Team |
| **Technical Story** | Define DR strategy for financial services platform in ap-southeast-1 with 99.9% availability target |

---

## Context

Financial services platform requires **disaster recovery** (DR) planning for:
- **Regional outage:** AWS ap-southeast-1 (Singapore) unavailable (rare but possible: network partitions, power failures, natural disasters)
- **Data loss:** Accidental deletion (human error: `kubectl delete`, misconfigured pipeline)
- **Corruption:** Bad deployment, database schema migration failure
- **Ransomware:** Malicious actor encrypts cluster resources

**Recovery objectives:**
- **RTO (Recovery Time Objective):** How long to restore service? (Target: <4 hours for backup/restore baseline)
- **RPO (Recovery Point Objective):** How much data loss acceptable? (Target: <1 hour)

**Components to backup:**
- **Kubernetes state:** Deployments, ConfigMaps, Secrets, PVCs (Velero)
- **Persistent volumes:** EBS volumes (EBS snapshots)
- **Databases:** RDS/Aurora (automated backups, snapshots)
- **Object storage:** S3 (versioning, cross-region replication)
- **Git:** Application code, Helm charts, ArgoCD manifests (already version-controlled)

**Key decisions:**
1. **DR strategy:** Backup/restore vs Pilot light vs Warm standby vs Active-active
2. **Backup frequency:** Hourly vs daily?
3. **Retention:** 30 days (compliance baseline) vs longer?
4. **Secondary region:** ap-southeast-2 (Sydney) vs ap-northeast-1 (Tokyo)?
5. **Failover:** Manual vs automated?

---

## Decision

**Baseline Strategy:** **Backup/Restore** (RTO: <4 hours, RPO: <1 hour, lowest cost)  
**Future Option:** **Pilot Light** (RTO: <30 minutes, RPO: <5 minutes, document for future if business demands it)

**Backup Components:**
- **Velero:** Hourly cluster state backups (Deployments, ConfigMaps, Secrets) → S3 (KMS-encrypted, 30-day retention)
- **EBS snapshots:** Hourly automated snapshots (persistent volumes) → 30-day retention
- **RDS automated backups:** Continuous backups (point-in-time recovery, 7-day retention) + daily manual snapshots (30-day retention)
- **S3 cross-region replication:** Real-time replication ap-southeast-1 → ap-southeast-2 (versioning enabled)
- **Git:** Already version-controlled (source of truth, no additional backup needed)

**Secondary Region:** **ap-southeast-2 (Sydney)** (closest region, <10ms latency, same regulatory jurisdiction)

**Failover:** **Manual** (platform team executes runbook) — automated failover not justified for baseline backup/restore strategy

---

## Alternatives Considered

### Option 1: Backup/Restore (CHOSEN for Baseline)

**How it works:**
1. **Velero** takes hourly backups of cluster state (Deployments, ConfigMaps, Secrets, PVCs) → S3 bucket (ap-southeast-1)
2. **EBS** automated snapshots (hourly) → retained 30 days
3. **RDS** automated backups (continuous, 7-day PITR) + manual snapshots (daily, 30-day retention)
4. **S3** cross-region replication → ap-southeast-2 (real-time)

**Recovery procedure (ap-southeast-1 region outage):**
1. Provision new EKS cluster in **ap-southeast-2** (Terraform, ~20 min)
2. Restore Velero backup from S3 (replicated to ap-southeast-2) → cluster state (~10 min)
3. Restore RDS from latest snapshot in ap-southeast-2 (promote read replica if pilot light enabled, or restore from snapshot ~20 min)
4. ArgoCD re-syncs workloads from Git (self-heal, ~5 min)
5. Update Route 53 DNS (weighted routing or failover policy, ~5 min TTL propagation)
6. **Total RTO:** ~60 minutes (optimistic) to ~4 hours (realistic, including testing and validation)

**Pros:**
- ✅ **Lowest cost:** No idle secondary cluster (only S3 storage cost $0.023/GB/month)
- ✅ **Simple:** Single production cluster, backups to S3, restore on-demand
- ✅ **Compliance:** 30-day retention meets PCI-DSS, SOC2 requirements
- ✅ **RPO <1 hour:** Velero hourly backups, RDS continuous backups (PITR to any second within 7 days)

**Cons:**
- ❌ **Slowest RTO:** Provisioning new cluster + restoring backups = 1-4 hours downtime
- ❌ **Manual:** Requires runbook execution (human in the loop, risk of errors)
- ❌ **Testing overhead:** DR drills must provision full cluster (expensive, time-consuming)

**Cost (monthly):**
- Velero S3 storage: ~50 GB/day × 30 days = 1.5 TB × $0.023/GB = **$35/month**
- EBS snapshots: ~500 GB × 30 days (incremental) = 15 TB × $0.05/GB = **$750/month**
- RDS automated backups: Included (no additional cost within backup retention window)
- S3 cross-region replication: 1.5 TB × $0.02/GB (replication) + $0.025/GB (storage ap-southeast-2) = **$30 + $38 = $68/month**
- **Total: ~$853/month**

**Verdict:** **Sufficient for 99.9% availability target** (43 min downtime/month = acceptable). Most cost-effective baseline.

---

### Option 2: Pilot Light (Future Enhancement)

**How it works:**
1. **Secondary EKS cluster** in ap-southeast-2 (scaled down, 1 node per AZ, no workloads running)
2. **RDS read replica** in ap-southeast-2 (continuous replication, <5 sec lag)
3. **S3 cross-region replication** (real-time)
4. **Route 53 health checks** (monitor primary ALB, automatic failover DNS if unhealthy)

**Recovery procedure:**
1. **Detect outage:** Route 53 health check fails (or manual detection)
2. **Scale up secondary cluster:** Karpenter provisions nodes (~2 min)
3. **Promote RDS read replica** to primary (~5 min)
4. **ArgoCD syncs workloads** from Git (~2 min)
5. **Route 53 DNS failover** (automatic or manual update, ~5 min TTL)
6. **Total RTO:** ~15-30 minutes

**Pros:**
- ✅ **Faster RTO:** <30 min (vs 1-4 hr for backup/restore)
- ✅ **Lower RPO:** RDS read replica <5 sec lag (vs <1 hr for backup/restore)
- ✅ **Automated failover option:** Route 53 health checks can trigger DNS failover automatically
- ✅ **Testing easier:** Secondary cluster exists, can run DR drills without full provisioning

**Cons:**
- ❌ **Cost:** Secondary cluster (even scaled down) = ~30% of primary cluster cost (**$2,500/month** for idle cluster + RDS read replica)
- ❌ **Operational complexity:** Manage 2 clusters (upgrades, addons, monitoring)
- ❌ **Data consistency risk:** Read replica lag during high write load (could lose 5-10 sec of transactions during failover)

**Cost (monthly):**
- Secondary EKS control plane: $0.10/hr × 730 hr = **$73/month**
- Secondary cluster nodes (scaled down): 3× m6i.large On-Demand = $0.096/hr × 3 × 730 hr = **$210/month**
- RDS read replica: Same instance class as primary (e.g., db.r6i.2xlarge) = **$800/month**
- S3 replication: Same as backup/restore (**$68/month**)
- Networking: Cross-region data transfer (RDS replication) ~10 GB/day × 30 days × $0.02/GB = **$6/month**
- **Total: ~$1,157/month** (additional cost on top of backup/restore)

**When to upgrade:**
- Business requires **RTO <1 hour** (e.g., SLA penalty for >1 hr downtime)
- Regulatory requirement for **RPO <5 min** (e.g., real-time transaction processing)
- Cost justified by downtime cost (e.g., $10,000/hr revenue loss = pilot light ROI in 1 outage)

**Verdict:** **Document as future enhancement.** Not justified for initial deployment (99.9% SLA achievable with backup/restore). Re-evaluate after 6-12 months of prod operations.

---

### Option 3: Warm Standby

**How it works:**
- Secondary cluster fully provisioned (same capacity as primary)
- Workloads running but not serving production traffic (passive)
- RDS read replica promoted on failover

**Pros:**
- ✅ **Fastest RTO:** <5 min (just flip DNS)
- ✅ **Zero RPO:** Real-time replication

**Cons:**
- ❌ **Extremely expensive:** 2× primary cluster cost (**$10,000+/month** for duplicate infrastructure)
- ❌ **Waste:** Idle capacity (no traffic) = 50% infrastructure utilization

**Verdict:** **Overkill** for 99.9% SLA. Only justified for 99.99% or 99.999% SLAs (4 min or 26 sec annual downtime).

---

### Option 4: Multi-Region Active-Active

**How it works:**
- Two clusters (ap-southeast-1 + ap-southeast-2) both serving production traffic
- Global load balancer (Route 53 latency-based routing or CloudFront)
- Multi-region databases (Aurora Global Database or DynamoDB Global Tables)

**Pros:**
- ✅ **Zero RTO:** Traffic automatically routed to healthy region
- ✅ **Zero RPO:** Synchronous or near-synchronous replication
- ✅ **Performance:** Users routed to nearest region (lower latency)

**Cons:**
- ❌ **Extremely expensive:** 2× full production infrastructure (**$15,000+/month**)
- ❌ **Complexity:** Multi-region state management (distributed databases, cross-region IAM)
- ❌ **Overkill:** 99.9% SLA does not require zero downtime

**Verdict:** **Not justified** for financial services platform with 99.9% SLA. Consider only if business demands 99.99%+ SLA (<4 min annual downtime).

---

## Rationale

**Why Backup/Restore?**

1. **Cost-effective:** $853/month vs $1,157/month (pilot light) or $10,000+/month (warm standby). For 99.9% SLA (43 min downtime/month), backup/restore is sufficient.

2. **RTO <4 hours acceptable:** Financial services can tolerate 1-4 hr regional outage (extremely rare event). Cost of downtime ($5,000-$20,000 assuming $5,000/hr) < cost of pilot light ($1,157/month × 12 = $13,884/year).

3. **Compliance-ready:** 30-day backup retention meets PCI-DSS (Requirement 12.10.1: incident response plan), SOC2 (CC9.1: risk assessment).

4. **Simple:** Single production cluster, automated backups (Velero, RDS), restore on-demand (runbook). No multi-cluster operational complexity.

**When to upgrade to Pilot Light:**

| Scenario | Justification |
|----------|---------------|
| **Business demands RTO <1 hour** | SLA penalty for >1 hr downtime exceeds $1,157/month cost |
| **Downtime cost >$10,000/hr** | Pilot light ROI in single outage event |
| **Regulatory requirement** | Real-time transaction processing requires RPO <5 min |
| **Customer SLA commitments** | External SLA requires 99.95% availability (RTO <1 hr to meet target) |

**Why ap-southeast-2 (Sydney)?**

- **Proximity:** <10ms latency (vs ap-northeast-1 Tokyo ~70ms)
- **Regulatory:** Same APAC jurisdiction (no data residency concerns)
- **Cost:** Similar pricing to ap-southeast-1 (no premium)

---

## Consequences

### Positive

- ✅ **Cost-optimized:** $853/month (vs $1,157+ for pilot light) — sufficient for 99.9% SLA
- ✅ **Compliance-ready:** 30-day retention (PCI-DSS, SOC2), cross-region replication (data durability)
- ✅ **Simple:** Single production cluster, automated backups, restore on-demand
- ✅ **RPO <1 hour:** Velero hourly backups, RDS continuous backups (PITR)

### Negative

- ❌ **Slowest RTO:** 1-4 hours (vs <30 min for pilot light)
- ❌ **Manual failover:** Requires runbook execution (human error risk)
- ❌ **DR drill complexity:** Must provision full cluster (expensive, time-consuming test)

### Mitigations

- **RTO:** Document pilot light upgrade path (business can opt-in if downtime cost justifies it)
- **Manual failover:** Automate Terraform (provision cluster), Velero restore (CLI script), runbook in Git (step-by-step)
- **DR drills:** Quarterly DR drill (provision cluster in ap-southeast-2, restore Velero backup, validate services) — budget 2 hours downtime for drill

---

## Implementation Details

### Velero Backup Configuration

**Velero deployment (Helm via ArgoCD):**
```yaml
# values.yaml
configuration:
  backupStorageLocation:
  - name: aws-singapore
    provider: aws
    bucket: financial-services-eks-backups-apse1
    config:
      region: ap-southeast-1
      kmsKeyId: arn:aws:kms:ap-southeast-1:123456789012:key/abc123
  volumeSnapshotLocation:
  - name: aws-singapore
    provider: aws
    config:
      region: ap-southeast-1

schedules:
  hourly-backup:
    schedule: "0 * * * *"  # Every hour
    template:
      ttl: 720h  # 30 days
      includedNamespaces:
      - "*"
      excludedNamespaces:
      - kube-system
      - kube-public
      - kube-node-lease
      snapshotVolumes: true
```

**S3 bucket (cross-region replication):**
```hcl
# Terraform
resource "aws_s3_bucket" "velero_primary" {
  bucket = "financial-services-eks-backups-apse1"
  
  versioning {
    enabled = true
  }
  
  server_side_encryption_configuration {
    rule {
      apply_server_side_encryption_by_default {
        sse_algorithm     = "aws:kms"
        kms_master_key_id = aws_kms_key.velero.arn
      }
    }
  }
  
  lifecycle_rule {
    enabled = true
    
    expiration {
      days = 30
    }
  }
  
  replication_configuration {
    role = aws_iam_role.s3_replication.arn
    
    rules {
      id     = "replicate-to-sydney"
      status = "Enabled"
      
      destination {
        bucket        = aws_s3_bucket.velero_secondary.arn
        storage_class = "STANDARD_IA"
        
        encryption_configuration {
          replica_kms_key_id = aws_kms_key.velero_sydney.arn
        }
      }
    }
  }
}

resource "aws_s3_bucket" "velero_secondary" {
  provider = aws.sydney  # ap-southeast-2
  bucket   = "financial-services-eks-backups-apse2"
  
  versioning {
    enabled = true
  }
  
  server_side_encryption_configuration {
    rule {
      apply_server_side_encryption_by_default {
        sse_algorithm     = "aws:kms"
        kms_master_key_id = aws_kms_key.velero_sydney.arn
      }
    }
  }
}
```

### RDS Backup Configuration

```hcl
# Terraform
resource "aws_db_instance" "main" {
  identifier = "financial-services-primary"
  
  backup_retention_period = 7  # Days (continuous backups, PITR)
  backup_window           = "03:00-04:00"  # UTC
  
  copy_tags_to_snapshot = true
  
  snapshot_identifier = null  # For restore from snapshot
  
  # Manual snapshot via CLI (daily)
  # aws rds create-db-snapshot --db-instance-identifier financial-services-primary --db-snapshot-identifier manual-$(date +%Y%m%d)
}
```

### DR Runbook (Backup/Restore)

**Scenario: ap-southeast-1 region outage**

**Step 1: Assess outage (5 min)**
- Check AWS Service Health Dashboard (https://health.aws.amazon.com/)
- Verify region-wide outage (not just cluster issue)
- Notify stakeholders (incident response team, business continuity)

**Step 2: Provision new EKS cluster in ap-southeast-2 (20 min)**
```bash
# Terraform workspace for DR
cd terraform/eks-dr-sydney
terraform init
terraform apply -auto-approve

# Get kubeconfig
aws eks update-kubeconfig --region ap-southeast-2 --name financial-services-eks-platform-dr
```

**Step 3: Restore Velero backup (10 min)**
```bash
# Install Velero in new cluster
helm install velero vmware-tanzu/velero -f values-sydney.yaml

# List available backups (replicated from Singapore)
velero backup get --backup-location aws-sydney

# Restore latest hourly backup
LATEST_BACKUP=$(velero backup get --backup-location aws-sydney -o json | jq -r '.[0].metadata.name')
velero restore create --from-backup $LATEST_BACKUP --wait
```

**Step 4: Restore RDS from snapshot (20 min)**
```bash
# List latest snapshot
aws rds describe-db-snapshots --region ap-southeast-2 --db-instance-identifier financial-services-primary --query 'DBSnapshots[-1].DBSnapshotIdentifier'

# Restore RDS
aws rds restore-db-instance-from-db-snapshot \
  --region ap-southeast-2 \
  --db-instance-identifier financial-services-primary-dr \
  --db-snapshot-identifier <snapshot-id> \
  --db-instance-class db.r6i.2xlarge \
  --publicly-accessible false \
  --db-subnet-group-name eks-dr-sydney

# Wait for available status
aws rds wait db-instance-available --region ap-southeast-2 --db-instance-identifier financial-services-primary-dr
```

**Step 5: Update application configs (5 min)**
```bash
# Update RDS endpoint in Secrets Manager (ap-southeast-2)
aws secretsmanager update-secret --region ap-southeast-2 \
  --secret-id /eks/tenants/payments/db-endpoint \
  --secret-string "financial-services-primary-dr.abc123.ap-southeast-2.rds.amazonaws.com"

# ArgoCD will sync and restart pods with new endpoint (ESO refreshes secrets)
```

**Step 6: Update DNS (5 min)**
```bash
# Route 53 failover (manual update, or pre-configured health check)
aws route53 change-resource-record-sets --hosted-zone-id Z123456 --change-batch file://failover-to-sydney.json

# failover-to-sydney.json:
# {
#   "Changes": [{
#     "Action": "UPSERT",
#     "ResourceRecordSet": {
#       "Name": "api.example.com",
#       "Type": "A",
#       "AliasTarget": {
#         "HostedZoneId": "Z123456",
#         "DNSName": "dr-alb.ap-southeast-2.elb.amazonaws.com",
#         "EvaluateTargetHealth": true
#       }
#     }
#   }]
# }
```

**Step 7: Validate services (10 min)**
```bash
# Health checks
curl https://api.example.com/health

# Smoke tests
kubectl run test-pod --image=curlimages/curl -- curl http://payment-api.team-payments-prod.svc.cluster.local/health

# Monitor Datadog dashboards (ap-southeast-2 cluster)
```

**Total time: ~75 min (optimistic) to ~4 hours (realistic with validation and troubleshooting)**

---

## Testing & Validation

### Quarterly DR Drill

**Objective:** Validate backup/restore procedure, measure actual RTO/RPO

**Schedule:** Q1, Q2, Q3, Q4 (off-peak hours, Sunday 02:00-06:00 SGT)

**Steps:**
1. Provision EKS cluster in ap-southeast-2 (Terraform)
2. Restore latest Velero backup
3. Restore RDS from snapshot
4. Validate services (health checks, smoke tests)
5. Measure RTO (start to service available)
6. Tear down DR cluster (cost optimization)

**Success criteria:**
- RTO <4 hours
- RPO <1 hour (backup timestamp vs current time)
- All critical services healthy (payment-api, wallet-service, fraud-detection)
- Zero data loss (validate transaction IDs in restored RDS)

**Costs:**
- EKS cluster (4 hours) = 50 nodes × $0.384/hr × 4 hr = **$77**
- RDS (4 hours) = db.r6i.2xlarge × $1.20/hr × 4 hr = **$5**
- **Total per drill: ~$82** (acceptable for quarterly testing)

---

## Monitoring & Alerts

| Metric | Alert Threshold | Action |
|--------|----------------|--------|
| **Velero backup failures** | >2 consecutive failures | Page on-call (investigate S3 permissions, IPAMD errors, volume snapshot issues) |
| **Velero backup duration** | >15 min (hourly backup exceeds schedule) | Warning (investigate large PVC growth, optimize excludedNamespaces) |
| **RDS snapshot missing** | Daily manual snapshot not created | Warning (automated script failed, re-run manually) |
| **S3 replication lag** | >1 hour | Warning (investigate S3 replication config, bandwidth throttling) |
| **RDS backup retention** | <7 days | Critical (compliance violation, adjust backup_retention_period) |

---

## Research Sources

- [Velero Documentation](https://velero.io/docs/v1.14/)
- [AWS Backup for EKS](https://docs.aws.amazon.com/aws-backup/latest/devguide/backing-up-eks.html)
- [RDS Automated Backups](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_WorkingWithAutomatedBackups.html)
- [EKS Best Practices: Disaster Recovery](https://aws.github.io/aws-eks-best-practices/reliability/docs/disaster-recovery/)

---

## Related ADRs

- ADR-005: Security Posture (KMS encryption for backups)
- ADR-006: Observability Stack (CloudWatch alarms for backup failures)

---

**Status:** ✅ Accepted  
**Last Updated:** 2026-06-08
