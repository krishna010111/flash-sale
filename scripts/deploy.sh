#!/usr/bin/env bash
# Deploys everything inside the cluster. Safe to re-run.
#
#   1 kubeconfig            for the cluster in infra/10-eks
#   2 metrics-server, KEDA  Helm, pinned, sized for the playground's pod caps
#   3 namespaces + secrets  DB password, the lab's AWS keys, order-api's JWT keys
#   4 the three tiers       order-api (internal NLB + HPA), billing-worker, analytics-worker (KEDA)
#   5 waits for the NLB     writes its hostname to .logs/api-lb for `make edge`
#
# Variables (the Makefile sets them): IMAGE, CHECKOUT_MODE, DB_POOL_SIZE, DB_POOL_MIN_IDLE.
set -euo pipefail
cd "$(dirname "$0")/.."
TF="${TF:-terraform}"
REGION="${AWS_REGION:-us-east-1}"
KEDA_CHART_VERSION=2.21.0
METRICS_SERVER_CHART_VERSION=3.14.0

out() { $TF -chdir="infra/$1" output -raw "$2"; }
# Chart downloads (GitHub release assets) time out or reset on some home networks: try 5 times.
retry() { local n; for n in 1 2 3 4 5; do "$@" && return 0; echo "   attempt $n failed; retrying in 10 s"; sleep 10; done; return 1; }
step() { echo; echo ">> $*"; }

: "${IMAGE:?set IMAGE (make deploy sets it from the ECR registry and git commit)}"
[[ -s keys/access.pem && -s keys/id.pem ]] || { echo "no keys/: run scripts/keys.sh (make keys)"; exit 1; }
[[ -s .logs/shop-db-password ]] || { echo "no .logs/shop-db-password: run make passwords + make platform"; exit 1; }
: "${AWS_ACCESS_KEY_ID:?the lab keys must be in the environment (lab.env)}"

step "1/5 kubeconfig"
aws eks update-kubeconfig --region "$REGION" --name "$(out 10-eks cluster_name)" >/dev/null
kubectl get nodes -o wide

step "2/5 metrics-server $METRICS_SERVER_CHART_VERSION and KEDA $KEDA_CHART_VERSION"
# Charts come from charts/*.tgz when present. If GitHub downloads time out on your network, run
# `scripts/cloudshell.sh charts` in CloudShell: it puts them in S3, and they are fetched from there.
mkdir -p charts
MS_CHART=charts/metrics-server-$METRICS_SERVER_CHART_VERSION.tgz
KEDA_CHART=charts/keda-$KEDA_CHART_VERSION.tgz
if [[ ! -s $MS_CHART || ! -s $KEDA_CHART ]]; then
  ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
  aws s3 cp --recursive --quiet "s3://flash-charts-$ACCOUNT/" charts/ 2>/dev/null \
    && echo "charts from s3://flash-charts-$ACCOUNT" || true
fi
if [[ -s $MS_CHART && -s $KEDA_CHART ]]; then
  ms_src=("$MS_CHART"); keda_src=("$KEDA_CHART")
else
  helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/ >/dev/null 2>&1 || true
  helm repo add kedacore https://kedacore.github.io/charts >/dev/null 2>&1 || true
  retry helm repo update >/dev/null
  ms_src=(metrics-server/metrics-server --version "$METRICS_SERVER_CHART_VERSION")
  keda_src=(kedacore/keda --version "$KEDA_CHART_VERSION")
fi
retry helm upgrade --install metrics-server "${ms_src[@]}" -n kube-system \
  -f k8s/helm/metrics-server-values.yaml --wait --timeout 5m
# A half-failed earlier install leaves a release Helm refuses to upgrade ("has no deployed releases").
if helm status keda -n keda 2>/dev/null | grep -q "STATUS: failed"; then helm uninstall keda -n keda; fi
retry helm upgrade --install keda "${keda_src[@]}" -n keda --create-namespace \
  -f k8s/helm/keda-values.yaml --wait --timeout 10m

step "3/5 namespaces and secrets"
kubectl apply -f k8s/00-namespaces.yaml
secret_args=(--from-literal=DB_PASSWORD="$(cat .logs/shop-db-password)"
             --from-literal=AWS_ACCESS_KEY_ID="$AWS_ACCESS_KEY_ID"
             --from-literal=AWS_SECRET_ACCESS_KEY="$AWS_SECRET_ACCESS_KEY")
[[ -n "${AWS_SESSION_TOKEN:-}" ]] && secret_args+=(--from-literal=AWS_SESSION_TOKEN="$AWS_SESSION_TOKEN")
for ns in api sqs-workers kafka-workers; do
  kubectl -n "$ns" create secret generic app-secrets "${secret_args[@]}" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
done
kubectl -n api create secret generic jwt-keys --from-file=access.pem=keys/access.pem --from-file=id.pem=keys/id.pem \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
echo "secrets applied (app-secrets in 3 namespaces, jwt-keys in api)"

step "4/5 order-api, billing-worker, analytics-worker ($IMAGE)"
export IMAGE AWS_REGION="$REGION"
export DB_URL="jdbc:postgresql://$(out 20-platform data_host):5432/postgres"
export KAFKA_BOOTSTRAP="$(out 20-platform data_host):9092"
export SNS_TOPIC_ARN="$(out 20-platform sns_topic_arn)"
export BILLING_QUEUE_URL="$(out 20-platform billing_queue_url)"
export VPC_CIDR="$(out 20-platform vpc_cidr)"
# Cognito is optional at deploy time: without `make auth` first, staff tokens are simply refused.
export COGNITO_ISSUER="$(out 30-auth issuer 2>/dev/null || true)"; COGNITO_ISSUER="${COGNITO_ISSUER:-none}"
export CHECKOUT_MODE="${CHECKOUT_MODE:-naive}" DB_POOL_SIZE="${DB_POOL_SIZE:-10}" DB_POOL_MIN_IDLE="${DB_POOL_MIN_IDLE:-10}"
for f in k8s/10-api.yaml k8s/20-billing.yaml k8s/30-analytics.yaml; do
  scripts/subst.py "$f" | kubectl apply -f -
done
# Temporary (STS) lab keys also need the session token, or KEDA's SQS scaler gets 403s.
if [[ -n "${AWS_SESSION_TOKEN:-}" ]]; then
  kubectl -n sqs-workers patch triggerauthentication aws-keys --type=json -p \
    '[{"op":"add","path":"/spec/secretTargetRef/-","value":{"parameter":"awsSessionToken","name":"app-secrets","key":"AWS_SESSION_TOKEN"}}]'
fi
# Secrets don't restart pods by themselves: roll order-api so new keys/passwords take effect.
kubectl -n api rollout restart deploy/order-api >/dev/null
kubectl -n api rollout status deploy/order-api --timeout=5m

step "5/5 order-api's internal load balancer"
for _ in $(seq 1 60); do
  LB=$(kubectl -n api get svc order-api -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)
  [[ -n "$LB" ]] && break
  sleep 5
done
[[ -n "${LB:-}" ]] || { echo "no load balancer after 5 min: kubectl -n api describe svc order-api"; exit 1; }
mkdir -p .logs && echo "$LB" > .logs/api-lb
echo "order-api NLB: $LB  (make edge points api.flashsale.internal at it)"
echo "checkout=$CHECKOUT_MODE pool=$DB_POOL_SIZE/$DB_POOL_MIN_IDLE"
