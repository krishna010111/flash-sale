#!/usr/bin/env bash
# psql on the data box as the Postgres SUPERUSER, from a throwaway pod inside the cluster
# (neither your machine nor CloudShell can reach the box's private IP).
#
#   scripts/psql.sh                                  interactive
#   scripts/psql.sh -c 'SELECT count(*) FROM users'  one command
#
# Superuser on purpose: simulation 2's CREATE INDEX is a DBA job, not the app's ('shop' can't).
set -euo pipefail
cd "$(dirname "$0")/.."
TF="${TF:-terraform}"
HOST=$($TF -chdir=infra/20-platform output -raw data_host)
TTY=(); [[ -t 0 ]] && TTY=(-it)
exec kubectl run "psql-$RANDOM" --rm "${TTY[@]}" --restart=Never --quiet \
  --image=postgres:18 --env="PGPASSWORD=$(cat .logs/postgres-password)" \
  --overrides='{"spec":{"containers":[{"name":"psql","image":"postgres:18","resources":{"limits":{"cpu":"100m","memory":"128Mi"}}}]}}' \
  -- psql -h "$HOST" -U postgres "$@"
