# ADR-006: Observability Stack

| Status | Accepted |
|--------|----------|
| **Date** | 2026-06-08 |
| **Deciders** | Platform Architecture Team, SRE Team |
| **Technical Story** | Select observability tooling (logs, metrics, traces) for financial services platform with 99.9% availability target and compliance retention requirements |

---

## Context

Production EKS platform requires **comprehensive observability** for:
- **Incident detection:** Real-time alerting (API errors, pod crashes, node failures)
- **Root cause analysis:** Distributed tracing (identify slow services in microservice call chain)
- **Capacity planning:** Resource utilization trends (CPU, memory, network)
- **Compliance:** Audit log retention (30 days CloudWatch, 90 days OpenSearch, 7 years S3 archive)
- **SLO tracking:** Availability, latency, error rate dashboards

**Observability pillars:**
1. **Logs:** Application stdout/stderr, K8s events, EKS control plane, audit logs
2. **Metrics:** Cluster (nodes, pods), application (requests/sec, latency, errors), business (transactions, revenue)
3. **Traces:** Distributed tracing (microservice call chains, latency breakdown)

**Existing tooling** (pre-selected):
- CloudWatch (AWS-native logs + metrics)
- Datadog (real-time APM, metrics, logs SaaS)
- Prometheus + Grafana (open-source metrics)
- OpenSearch (audit logs, SIEM integration)

**Key decisions:**
1. **Log aggregation:** CloudWatch vs Datadog vs OpenSearch vs all three?
2. **Metrics backend:** CloudWatch Container Insights vs Datadog vs Prometheus vs hybrid?
3. **Tracing:** Datadog APM vs AWS X-Ray vs OpenTelemetry vs hybrid?
4. **Agent deployment:** DaemonSets (Fluent Bit, Datadog Agent, Node Exporter)
5. **Retention:** CloudWatch (30d), OpenSearch (90d audit), S3 archive (7y)

---

## Decision

**Hybrid observability stack:**

| Pillar | Primary Tool | Secondary Tool | Use Case |
|--------|--------------|----------------|----------|
| **Logs** | CloudWatch Logs | OpenSearch | CloudWatch = app logs (30d), OpenSearch = audit logs (90d) |
| **Metrics** | Datadog + Prometheus | CloudWatch Container Insights | Datadog = real-time app metrics, Prometheus = cluster/infra, CloudWatch = cost-effective baseline |
| **Traces** | Datadog APM | AWS X-Ray (optional) | Datadog = microservice traces, X-Ray = AWS SDK calls (RDS, S3, SQS) |
| **Dashboards** | Datadog + Grafana | | Datadog = real-time app dashboards, Grafana = cluster capacity planning |
| **Alerting** | Datadog Monitors | CloudWatch Alarms | Datadog = app-level alerts (error rate, latency), CloudWatch = infra alerts (node CPU, disk) |

**Agents deployed:**
- **Fluent Bit:** DaemonSet, forwards logs to CloudWatch + OpenSearch
- **Datadog Agent:** DaemonSet, collects metrics/traces/logs → Datadog SaaS
- **Prometheus Node Exporter:** DaemonSet, node-level metrics → Prometheus TSDB
- **Kube-state-metrics:** Deployment, K8s object metrics (pods, deployments) → Prometheus

---

## Alternatives Considered

### Part 1: Log Aggregation

#### Option 1: CloudWatch Logs Only

**Pros:**
- ✅ **AWS-native:** No external dependency, tight EKS integration
- ✅ **Cost-effective:** $0.50/GB ingested, $0.03/GB stored/month
- ✅ **Compliance:** KMS-encrypted, long retention (30d default, extendable)
- ✅ **Simple:** Fluent Bit → CloudWatch (no complex routing)

**Cons:**
- ❌ **Query limitations:** CloudWatch Insights = SQL-like but limited (no full-text search across logs)
- ❌ **UI:** Not as rich as Datadog Logs (no APM correlation, no log patterns)
- ❌ **No SIEM:** Not designed for security analytics (vs OpenSearch)

**Verdict:** Use CloudWatch for **application logs** (30-day compliance baseline), add OpenSearch for **audit logs** (SIEM).

---

#### Option 2: Datadog Logs

**Pros:**
- ✅ **Unified UI:** Logs + metrics + traces in one dashboard (correlated by request ID)
- ✅ **Rich querying:** Full-text search, log patterns, anomaly detection
- ✅ **APM correlation:** Click trace → see related logs (powerful for debugging)

**Cons:**
- ❌ **Cost:** $0.10/GB ingested + $1.70/million log events indexed (expensive at 500-1000 pods)
- ❌ **Compliance risk:** Logs leave AWS (Datadog SaaS in US) — may violate data residency rules
- ❌ **Retention:** 15-day default (must pay extra for longer retention)

**Verdict:** Use Datadog Logs for **real-time debugging** (short retention), keep CloudWatch for **compliance** (long retention, AWS-native).

---

#### Option 3: OpenSearch

**Pros:**
- ✅ **SIEM-ready:** Full-text search, aggregations, security analytics
- ✅ **Compliance:** Long retention (90 days), KMS-encrypted
- ✅ **Audit logs:** Purpose-built for security event correlation

**Cons:**
- ❌ **Operational overhead:** Manage OpenSearch cluster (scaling, upgrades, backups)
- ❌ **Cost:** OpenSearch instance hours + storage (more expensive than CloudWatch for app logs)
- ❌ **Not real-time:** Query latency higher than Datadog (batch ingestion)

**Verdict:** Use OpenSearch for **audit logs only** (EKS API audit, VPC Flow Logs, Security Group changes) — not for application logs (too expensive).

---

#### Option 4: Hybrid (CHOSEN)

**Architecture:**
- **Fluent Bit DaemonSet** → routes logs based on namespace:
  - `kube-system`, `karpenter`, `argocd` → CloudWatch `/aws/eks/platform/` log group
  - Tenant namespaces → CloudWatch `/aws/eks/application/` log group
  - EKS audit logs → OpenSearch `eks-audit-*` index

**Routing logic:**
```ini
# Fluent Bit config
[OUTPUT]
    Name cloudwatch_logs
    Match kube.*team-*  # Tenant namespace logs
    log_group_name /aws/eks/application
    log_stream_prefix ${NAMESPACE_NAME}-
    auto_create_group true

[OUTPUT]
    Name opensearch
    Match audit.*  # EKS audit logs
    Host opensearch.example.com
    Port 443
    Index eks-audit
    TLS On
    AWS_Auth On
```

**Why hybrid wins:**
- CloudWatch = cost-effective for high-volume app logs (30-day retention)
- OpenSearch = security analytics for audit logs (90-day retention, SIEM integration)
- Datadog = real-time debugging (optional, short retention)

---

### Part 2: Metrics Backend

#### Option 1: CloudWatch Container Insights

**Pros:**
- ✅ **AWS-native:** No agent deployment (uses CloudWatch Agent)
- ✅ **Cost-effective:** $0.30/metric/month (cheap for baseline monitoring)
- ✅ **EKS-integrated:** Automatic cluster metrics (node CPU, pod count, etc.)

**Cons:**
- ❌ **Limited metrics:** No custom app metrics (e.g., requests/sec, queue depth)
- ❌ **UI:** CloudWatch dashboards = basic (not as rich as Datadog/Grafana)
- ❌ **No APM:** Cannot correlate metrics with traces

**Verdict:** Use Container Insights as **cost-effective baseline** (node CPU, pod count), add Datadog/Prometheus for **custom metrics**.

---

#### Option 2: Datadog

**Pros:**
- ✅ **Real-time:** <10s metric latency (vs CloudWatch ~1 min)
- ✅ **Custom metrics:** StatsD/DogStatsD integration (app-level metrics)
- ✅ **APM correlation:** Metrics + traces + logs in one UI
- ✅ **Rich dashboards:** Pre-built K8s, AWS, language-specific dashboards

**Cons:**
- ❌ **Cost:** $15/host/month + $0.10/100 custom metrics (expensive at 50+ nodes)
- ❌ **Vendor lock-in:** Proprietary agent, dashboards not portable

**Verdict:** Use Datadog for **real-time app metrics** (requests/sec, latency, error rate) — worth the cost for incident detection.

---

#### Option 3: Prometheus + Grafana

**Pros:**
- ✅ **Open-source:** No vendor lock-in, community-driven
- ✅ **Flexible:** PromQL = powerful query language
- ✅ **K8s-native:** Service discovery, pod annotations for scraping
- ✅ **Cost:** Free (self-hosted), only infrastructure cost

**Cons:**
- ❌ **Operational overhead:** Manage Prometheus TSDB (storage, retention, HA)
- ❌ **No APM:** Metrics only (no distributed tracing)
- ❌ **Limited long-term storage:** Default 15-day retention (need Thanos/Cortex for long-term)

**Verdict:** Use Prometheus for **cluster/infra metrics** (node CPU, pod count, K8s API server metrics) — complement to Datadog app metrics.

---

#### Option 4: Hybrid (CHOSEN)

**Why hybrid?**

| Metric Type | Tool | Rationale |
|------------|------|-----------|
| **Cluster metrics** (node CPU, pod count, K8s API latency) | Prometheus | Open-source, K8s-native, cost-effective |
| **Application metrics** (requests/sec, latency p95, error rate) | Datadog | Real-time, APM correlation, rich dashboards |
| **AWS service metrics** (RDS CPU, ALB request count, NAT Gateway bytes) | CloudWatch | AWS-native, no agent needed |

**Prometheus scrapes:**
- Node Exporter (node-level metrics)
- Kube-state-metrics (K8s object state)
- Karpenter metrics (provisioning duration, consolidation savings)
- VPC CNI metrics (IP allocation, prefix delegation)

**Datadog collects:**
- Application custom metrics (via StatsD)
- Distributed traces (Datadog APM)
- Service-level metrics (requests, latency, errors)

**CloudWatch Container Insights:**
- Baseline cluster metrics (cost-effective fallback)
- CloudWatch Alarms for infra (node CPU >80%, disk >85%)

---

### Part 3: Distributed Tracing

#### Option 1: Datadog APM (CHOSEN)

**How it works:**
- Datadog Agent auto-instruments apps (Java, Python, Node.js, Go via language tracer)
- Trace context propagated via HTTP headers (`x-datadog-trace-id`)
- UI: Flame graphs, service dependency map, latency breakdown

**Pros:**
- ✅ **Auto-instrumentation:** Drop in tracer library, no code changes (for supported languages)
- ✅ **APM correlation:** Traces → logs → metrics in one UI
- ✅ **Service map:** Visualize microservice dependencies
- ✅ **Profiling:** CPU/memory profiling (find hot code paths)

**Cons:**
- ❌ **Cost:** $31/host/month for APM (on top of $15/host for infra monitoring)
- ❌ **Vendor lock-in:** Proprietary agent, cannot switch to OpenTelemetry without re-instrumentation

**Verdict:** Use Datadog APM for **microservice tracing** — worth the cost for root cause analysis in financial services (MTTR reduction).

---

#### Option 2: AWS X-Ray

**Pros:**
- ✅ **AWS-native:** Deep integration with AWS SDK (RDS, S3, SQS calls traced)
- ✅ **Cost:** $5/1M traces + $0.50/1M traces retrieved (cheaper than Datadog APM)

**Cons:**
- ❌ **Limited language support:** Best for AWS SDK calls, not app-level tracing
- ❌ **No APM correlation:** X-Ray = separate UI (not correlated with Datadog metrics/logs)
- ❌ **Instrumentation overhead:** Must add X-Ray SDK to app code

**Verdict:** Use X-Ray **optionally** for AWS SDK tracing (complement to Datadog APM) — e.g., trace S3 upload latency, RDS query duration.

---

#### Option 3: OpenTelemetry

**Pros:**
- ✅ **Vendor-neutral:** Export to any backend (Datadog, Jaeger, Zipkin, Tempo)
- ✅ **CNCF standard:** Future-proof, community-driven

**Cons:**
- ❌ **Maturity:** Still evolving (not as mature as Datadog APM)
- ❌ **Complexity:** Must configure collectors, exporters, samplers
- ❌ **No auto-instrumentation:** Requires code changes (vs Datadog auto-instrument)

**Verdict:** Use OpenTelemetry for **new services** if vendor-neutrality is critical. Stick with Datadog APM for **existing services** (faster time-to-value).

---

## Rationale

**Why hybrid observability wins:**

1. **Cost optimization:**
   - **CloudWatch:** $0.50/GB logs (cheap for high-volume app logs) vs Datadog $0.10/GB + $1.70/million events (expensive)
   - **Prometheus:** Free (self-hosted) vs Datadog $15/host (expensive for cluster metrics)
   - **Hybrid strategy:** CloudWatch + Prometheus for commodity metrics, Datadog for high-value app metrics = **30-40% cost savings** vs Datadog-only

2. **Compliance:**
   - **CloudWatch:** Logs stay in AWS (data residency), KMS-encrypted, 30-day retention (PCI-DSS, SOC2)
   - **OpenSearch:** Audit logs (90-day retention, SIEM integration, security analytics)
   - **S3 archive:** 7-year retention (regulatory requirement, Glacier Deep Archive = $0.00099/GB/month)

3. **Incident response:**
   - **Datadog:** Real-time alerting (<10s metric latency), APM correlation (trace → logs → metrics), rich dashboards
   - **Prometheus:** K8s-native metrics (HPA autoscaling signals, Karpenter metrics)
   - **CloudWatch Alarms:** Infra alerts (node CPU, disk) → PagerDuty

4. **Best-of-breed:**
   - **CloudWatch:** Best for AWS-native logs (EKS control plane, VPC Flow Logs)
   - **Datadog:** Best for real-time app observability (APM, custom metrics)
   - **Prometheus:** Best for K8s cluster metrics (open-source, no cost)
   - **OpenSearch:** Best for security analytics (SIEM, audit logs)

**Why not single-tool?**

| Strategy | Pros | Cons | Verdict |
|----------|------|------|---------|
| **CloudWatch-only** | AWS-native, cost-effective | Limited querying, no APM, no custom metrics | ❌ Not sufficient for 99.9% SLA |
| **Datadog-only** | Unified UI, APM, real-time | Expensive ($50/host/month all-in), data residency risk | ❌ Too expensive for commodity metrics |
| **Prometheus-only** | Open-source, K8s-native | No APM, no logs, operational overhead | ❌ No tracing, harder to debug incidents |

**Hybrid = best balance** of cost, compliance, and incident response capability.

---

## Consequences

### Positive

- ✅ **Cost-optimized:** 30-40% savings vs Datadog-only (CloudWatch + Prometheus for commodity metrics)
- ✅ **Compliance-ready:** CloudWatch 30d, OpenSearch 90d audit, S3 7y archive (PCI-DSS, SOC2)
- ✅ **Real-time incident detection:** Datadog <10s latency, APM correlation, PagerDuty integration
- ✅ **Data residency:** Logs stay in AWS (CloudWatch, OpenSearch), no compliance risk
- ✅ **Best-of-breed:** Each tool optimized for its use case (CloudWatch = AWS-native, Datadog = APM, Prometheus = K8s)

### Negative

- ❌ **Operational complexity:** Manage 4 observability tools (CloudWatch, Datadog, Prometheus, OpenSearch)
- ❌ **Alert fatigue risk:** Alerts from CloudWatch + Datadog → must deduplicate in PagerDuty
- ❌ **Learning curve:** Team must learn multiple UIs (CloudWatch Insights, Datadog, Grafana, OpenSearch)

### Mitigations

- **Complexity:** Use Terraform + ArgoCD to automate deployment (Fluent Bit, Datadog Agent, Prometheus, Grafana)
- **Alert fatigue:** Route alerts to PagerDuty with severity (Critical = Datadog app errors, Medium = CloudWatch infra warnings)
- **Learning curve:** Standardize on Datadog for **real-time debugging** (incidents), Grafana for **capacity planning** (monthly reviews), CloudWatch for **compliance** (audit queries)

---

## Implementation Details

### Log Pipeline Architecture

```
┌─────────────────┐
│  Application    │
│  Pods           │
│  (stdout/stderr)│
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│  Fluent Bit     │
│  (DaemonSet)    │
│  - Parse JSON   │
│  - Filter PII   │
│  - Route logs   │
└────────┬────────┘
         │
         ├──────────────────┬──────────────────┐
         ▼                  ▼                  ▼
┌──────────────────┐ ┌──────────────┐ ┌──────────────┐
│  CloudWatch Logs │ │  OpenSearch  │ │  Datadog     │
│  (30d retention) │ │  (90d audit) │ │  (15d debug) │
│  KMS-encrypted   │ │  KMS-encrypt │ │  Optional    │
└──────────────────┘ └──────────────┘ └──────────────┘
         │
         ▼
┌──────────────────┐
│  S3 Archive      │
│  (7y retention)  │
│  Glacier Deep    │
└──────────────────┘
```

### Metrics Architecture

```
┌─────────────────────────────────┐
│  Kubernetes Cluster             │
│  - Pods (app metrics via StatsD)│
│  - Nodes (Node Exporter)        │
│  - K8s API (Kube-state-metrics) │
└─────────────────────────────────┘
         │
         ├──────────────────┬──────────────────┐
         ▼                  ▼                  ▼
┌──────────────────┐ ┌──────────────┐ ┌──────────────┐
│  Datadog Agent   │ │  Prometheus  │ │  CloudWatch  │
│  (real-time)     │ │  (15d TSDB)  │ │  (baseline)  │
│  - App metrics   │ │  - Cluster   │ │  - Container │
│  - Traces        │ │  - Infra     │ │    Insights  │
└──────────────────┘ └──────────────┘ └──────────────┘
         │                  │
         ▼                  ▼
┌──────────────────┐ ┌──────────────┐
│  Datadog SaaS    │ │  Grafana     │
│  (dashboards)    │ │  (dashboards)│
└──────────────────┘ └──────────────┘
```

### Agent Deployment

**Fluent Bit:**
```yaml
apiVersion: v1
kind: DaemonSet
metadata:
  name: fluent-bit
  namespace: logging
spec:
  selector:
    matchLabels:
      app: fluent-bit
  template:
    metadata:
      labels:
        app: fluent-bit
    spec:
      serviceAccountName: fluent-bit  # Pod Identity role
      containers:
      - name: fluent-bit
        image: public.ecr.aws/aws-observability/aws-for-fluent-bit:2.33.0
        env:
        - name: AWS_REGION
          value: "ap-southeast-1"
        - name: CLUSTER_NAME
          value: "financial-services-eks-platform"
        volumeMounts:
        - name: varlog
          mountPath: /var/log
        - name: varlibdockercontainers
          mountPath: /var/lib/docker/containers
          readOnly: true
        - name: fluent-bit-config
          mountPath: /fluent-bit/etc/
      volumes:
      - name: varlog
        hostPath:
          path: /var/log
      - name: varlibdockercontainers
        hostPath:
          path: /var/lib/docker/containers
      - name: fluent-bit-config
        configMap:
          name: fluent-bit-config
```

**Datadog Agent:**
```yaml
apiVersion: datadoghq.com/v2alpha1
kind: DatadogAgent
metadata:
  name: datadog
  namespace: monitoring
spec:
  global:
    credentials:
      apiSecret:
        secretName: datadog-secret
        keyName: api-key
    site: us3.datadoghq.com
    clusterName: financial-services-eks-platform
  features:
    apm:
      enabled: true
      hostPort: 8126
    logCollection:
      enabled: false  # Use Fluent Bit for logs (cost optimization)
    processDiscovery:
      enabled: true
    kubeStateMetricsCore:
      enabled: true
  override:
    nodeAgent:
      resources:
        requests:
          cpu: 200m
          memory: 256Mi
        limits:
          cpu: 500m
          memory: 512Mi
```

**Prometheus (Helm):**
```yaml
# values.yaml
prometheus:
  prometheusSpec:
    retention: 15d
    storageSpec:
      volumeClaimTemplate:
        spec:
          accessModes: ["ReadWriteOnce"]
          resources:
            requests:
              storage: 50Gi
    resources:
      requests:
        cpu: 500m
        memory: 2Gi
      limits:
        cpu: 2
        memory: 4Gi

grafana:
  enabled: true
  adminPassword: <secret>
  persistence:
    enabled: true
    size: 10Gi
  datasources:
    datasources.yaml:
      apiVersion: 1
      datasources:
      - name: Prometheus
        type: prometheus
        url: http://prometheus-server:9090
        isDefault: true
```

---

## Monitoring & Retention

| Data Type | Tool | Retention | Cost (Estimate) |
|-----------|------|-----------|----------------|
| **Application logs** | CloudWatch | 30 days | $200/month (50 GB/day × $0.50/GB × 30d ÷ 30) |
| **Audit logs** | OpenSearch | 90 days | $300/month (r6g.large.search × 3 AZs) |
| **Archive logs** | S3 Glacier Deep | 7 years | $50/month (50 TB × $0.00099/GB/month) |
| **Cluster metrics** | Prometheus | 15 days | $50/month (50 GB storage EBS) |
| **App metrics + traces** | Datadog | 15 days | $1,500/month (50 hosts × $31/host APM) |
| **CloudWatch metrics** | CloudWatch | 15 months (default) | $150/month (~500 custom metrics) |
| **Total** | | | **~$2,250/month** |

---

## Alerting Strategy

| Alert Type | Tool | Destination | Severity |
|-----------|------|-------------|----------|
| **App errors** (error rate >5%) | Datadog Monitor | PagerDuty | Critical |
| **API latency** (p95 >500ms) | Datadog Monitor | PagerDuty | High |
| **Node CPU** (>80% for >5 min) | CloudWatch Alarm | PagerDuty | Medium |
| **Disk usage** (>85%) | CloudWatch Alarm | PagerDuty | Medium |
| **Pod CrashLoopBackOff** (>5 min) | Datadog Monitor | PagerDuty | High |
| **Karpenter provisioning failures** | Prometheus Alert | PagerDuty | Critical |
| **Security: Failed auth** (>5/min) | OpenSearch Alert | PagerDuty + SOC | Critical |

---

## Research Sources

- [EKS Observability Best Practices](https://aws.github.io/aws-eks-best-practices/observability/)
- [Datadog Kubernetes Monitoring](https://docs.datadoghq.com/containers/kubernetes/)
- [Prometheus Operator](https://prometheus-operator.dev/)
- [AWS for Fluent Bit](https://github.com/aws/aws-for-fluent-bit)
- [OpenSearch Documentation](https://opensearch.org/docs/latest/)

---

## Related ADRs

- ADR-004: Addon Management (Fluent Bit, Datadog, Prometheus managed via ArgoCD)
- ADR-005: Security Posture (Audit logs to OpenSearch for SIEM)
- ADR-007: Multi-Tenancy (Per-namespace log routing)

---

**Status:** ✅ Accepted  
**Last Updated:** 2026-06-08
