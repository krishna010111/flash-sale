#!/usr/bin/env bash
# Run INSIDE AWS CloudShell (console → CloudShell icon), in a clone of this repo:
#
#   git clone https://github.com/krishna010111/flash-sale.git && cd flash-sale
#   scripts/cloudshell.sh build            build the order-api image, push it to ECR, print its URI
#   scripts/cloudshell.sh k6 <alb-url> [k6 args...]   run load/shop.js from inside AWS
#
# Why CloudShell: it sits inside AWS's network, so the ~300 MB of Maven and image layers move at
# data-centre speed, not over home Wi-Fi (the 13 Dec lab lost 30+ minutes to resets on uploads).
# The image tag is the git commit, so `make deploy TAG=<it>` on your laptop deploys exactly this.
set -euo pipefail
cd "$(dirname "$0")/.."
REGION="${AWS_REGION:-us-east-1}"
REPO=order-api
K6_VERSION=2.4.0

build() {
  local account registry tag
  account=$(aws sts get-caller-identity --query Account --output text)
  registry="$account.dkr.ecr.$REGION.amazonaws.com"
  tag=$(git rev-parse --short HEAD)
  aws ecr describe-repositories --repository-names "$REPO" --region "$REGION" >/dev/null 2>&1 \
    || aws ecr create-repository --repository-name "$REPO" --region "$REGION" \
         --image-scanning-configuration scanOnPush=true --query repository.repositoryUri --output text
  # CloudShell has Docker but no Java: Maven runs in a container, Jib pushes straight to ECR
  # (no local image, no docker push). ~/.m2 is cached between runs in CloudShell's home (1 GB).
  # The password is a 12-hour ECR token.
  docker run --rm -v "$PWD/service:/src" -v "$HOME/.m2:/root/.m2" -w /src \
    public.ecr.aws/docker/library/maven:3.9-eclipse-temurin-21 \
    mvn -B -q package -DskipTests jib:build \
      -Djib.to.image="$registry/$REPO:$tag" \
      -Djib.to.auth.username=AWS -Djib.to.auth.password="$(aws ecr get-login-password --region "$REGION")"
  aws ecr describe-images --repository-name "$REPO" --image-ids imageTag="$tag" --region "$REGION" \
    --query 'imageDetails[0].[imageTags[0],imageSizeInBytes]' --output text
  echo
  echo "pushed $registry/$REPO:$tag"
  echo "on your laptop:  make deploy TAG=$tag"
}

k6run() {
  local base="${1:?usage: cloudshell.sh k6 http://<alb-dns> [k6 args]}"; shift
  if [[ ! -x "$HOME/bin/k6" ]]; then
    mkdir -p "$HOME/bin"
    curl -fsSL "https://github.com/grafana/k6/releases/download/v${K6_VERSION}/k6-v${K6_VERSION}-linux-amd64.tar.gz" \
      | tar xz -C /tmp
    mv "/tmp/k6-v${K6_VERSION}-linux-amd64/k6" "$HOME/bin/k6"
  fi
  "$HOME/bin/k6" run -e BASE="$base" "$@" load/shop.js
}

case "${1:-}" in
  build) build ;;
  k6) shift; k6run "$@" ;;
  *) sed -n '2,11p' "$0"; exit 1 ;;
esac
