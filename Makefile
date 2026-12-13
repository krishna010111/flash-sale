# Flash-sale lab. Run from the toolbox (scripts/toolbox.sh) with the lab's keys in lab.env.
# Image builds and k6 run in AWS CloudShell instead: scripts/cloudshell.sh.
#
# A fresh lab, in order (README has the timeline):
#   make reset passwords keys     forget the last lab's state; new DB passwords and JWT keys
#   make eks-bg                   EKS in the background (~15 min): tail -f .logs/eks.log
#   make platform                 data box (Kafka, Postgres + 1M users, Redis), SNS/SQS, private DNS
#   (CloudShell) scripts/cloudshell.sh build      -> prints TAG
#   make auth staff               Cognito pool + a staff user with TOTP MFA, CLI login
#   make deploy TAG=<tag>         KEDA, metrics-server, order-api, billing + analytics workers
#   make edge                     S3 bucket, kong.yml, 3 Kong EC2s behind the public ALB
#   make ui                       build the Angular shop and publish it to the S3 website
#   make ui-local                 the same shop on http://localhost:8000 (Cognito staff login works here)
#
# Simulations: make checkout MODE=naive|atomic · make pool SIZE=5 IDLE=2 · make psql · make watch
# Diagnostics: make check · make data-status · make outputs

SHELL    := /bin/bash
REGION   ?= us-east-1
CLUSTER  ?= flashsale
TF       ?= terraform
STAFF    ?= staff
# Kong rate limit (per client IP, per second) and how it counts (redis = shared by the 3 Kongs).
# High by default: k6 runs from ONE CloudShell IP, so a low limit would turn the simulations into
# a wall of 429s. Lower it on purpose (make edge RATE=20) to see the limit work; that re-creates
# the 3 Kong instances (~3-5 min of 502s).
RATE     ?= 1000
RL_POLICY ?= redis
# Starting state of the simulation switches.
CHECKOUT_MODE ?= naive
DB_POOL_SIZE  ?= 10
DB_POOL_MIN_IDLE ?= $(DB_POOL_SIZE)

export AWS_REGION := $(REGION)
# Evaluated by the shell when the recipe line runs (not by make before the recipe starts), so a
# target can read an output that an earlier line of the same recipe just created.
out = $$($(TF) -chdir=infra/$(1) output -raw $(2))
REGISTRY = $(shell aws sts get-caller-identity --query Account --output text).dkr.ecr.$(REGION).amazonaws.com
# No -upgrade: eks-bg and platform run init at the same time and share the plugin cache.
init = $(TF) -chdir=infra/$(1) init -input=false >/dev/null

.PHONY: check reset passwords keys eks eks-bg platform data-status auth staff totp deploy checkout pool workers crowd \
        kong edge ui ui-config ui-local psql watch outputs down

check:
	@aws sts get-caller-identity --query '[Account,Arn]' --output text 2>/dev/null \
	  || echo "AWS     credentials not accepted: is a lab running, and are its keys in lab.env? Then restart the toolbox."
	@for t in $(TF) aws kubectl helm jq node npm python3 openssl; do \
	  command -v $$t >/dev/null && echo "ok      $$t" || echo "MISSING $$t"; done

# Every lab is a new, empty account: old state would point at resources that no longer exist.
reset:
	rm -rf infra/*/terraform.tfstate* infra/*/.terraform .logs/*.log .logs/api-lb .logs/token-* .logs/idtoken-* \
	       .logs/pw-* .logs/totp-* kong/kong.yml ui/shop/public/config.json
	@echo "state cleared (passwords and keys kept: make passwords keys only creates missing ones)"

passwords:
	@mkdir -p .logs; umask 077; \
	for f in postgres-password shop-db-password; do \
	  [ -s .logs/$$f ] || openssl rand -hex 16 > .logs/$$f; done; echo "DB passwords in .logs/ (gitignored)"

keys:
	scripts/keys.sh

# create_eks_roles: see infra/10-eks/iam.tf. Decided here so it stays stable across applies.
eks:
	$(call init,10-eks)
	@if $(TF) -chdir=infra/10-eks state list 2>/dev/null | grep -q '^aws_iam_role.cluster'; then roles=true; \
	elif aws iam get-role --role-name eksClusterRole >/dev/null 2>&1; then roles=false; \
	else roles=true; fi; echo ">> create_eks_roles=$$roles"; \
	$(TF) -chdir=infra/10-eks apply -input=false -auto-approve -var cluster_name=$(CLUSTER) -var region=$(REGION) -var create_eks_roles=$$roles

eks-bg:
	@mkdir -p .logs; nohup $(MAKE) eks > .logs/eks.log 2>&1 &
	@echo "EKS is building in the background (~15 min): tail -f .logs/eks.log"

platform: passwords
	$(call init,20-platform)
	$(TF) -chdir=infra/20-platform apply -input=false -auto-approve -var region=$(REGION) \
	  -var admin_cidr="$$(curl -fsS https://checkip.amazonaws.com | tr -d '[:space:]')/32" \
	  -var postgres_password="$$(cat .logs/postgres-password)" -var shop_password="$$(cat .logs/shop-db-password)"
	@echo "the data box takes ~4 min more to install, start and seed 1M users: make data-status"

# The data box's boot script writes progress to the serial console; no SSH needed.
data-status:
	@aws ec2 get-console-output --instance-id $(call out,20-platform,data_instance_id) --latest --output text \
	  | grep FLASHSALE | tail -n 8 || echo "no console output yet (it lags a few minutes)"

auth:
	$(call init,30-auth)
	$(TF) -chdir=infra/30-auth apply -input=false -auto-approve -var region=$(REGION)

# A Cognito staff user, then a CLI login (sets up TOTP MFA on first login): .logs/token-$(STAFF).
staff:
	TF=$(TF) scripts/cognito-user.sh $(STAFF) staff
	TF=$(TF) scripts/cognito-login.sh $(STAFF)

# The current 6-digit code for the staff user's TOTP secret, for the Cognito hosted UI's MFA prompt.
# (Or add .logs/totp-$(STAFF).secret to Google Authenticator as a "setup key".)
totp:
	@python3 -c 'import base64,hmac,hashlib,struct,time;s=open(".logs/totp-$(STAFF).secret").read().strip();k=base64.b32decode(s+"="*(-len(s)%8),True);d=hmac.new(k,struct.pack(">Q",int(time.time())//30),hashlib.sha1).digest();o=d[-1]&15;print("%06d"%((struct.unpack(">I",d[o:o+4])[0]&0x7fffffff)%10**6))'

deploy:
	@test -n "$(TAG)" || { echo "usage: make deploy TAG=<tag printed by scripts/cloudshell.sh build>"; exit 1; }
	TF=$(TF) IMAGE=$(REGISTRY)/order-api:$(TAG) CHECKOUT_MODE=$(CHECKOUT_MODE) \
	  DB_POOL_SIZE=$(DB_POOL_SIZE) DB_POOL_MIN_IDLE=$(DB_POOL_MIN_IDLE) scripts/deploy.sh

# Simulation switches: change env -> Kubernetes rolls the pods.
checkout:
	@test -n "$(MODE)" || { echo "usage: make checkout MODE=naive|atomic"; exit 1; }
	kubectl -n api set env deploy/order-api CHECKOUT_MODE=$(MODE)
	kubectl -n api rollout status deploy/order-api --timeout=5m

pool:
	@test -n "$(SIZE)" || { echo "usage: make pool SIZE=5 IDLE=2"; exit 1; }
	for ns_d in api/order-api sqs-workers/billing-worker kafka-workers/analytics-worker; do \
	  kubectl -n $${ns_d%/*} set env deploy/$${ns_d#*/} DB_POOL_SIZE=$(SIZE) DB_POOL_MIN_IDLE=$(or $(IDLE),$(SIZE)); done

# Hold the workers at N pods (KEDA's pause annotation), or hand them back to KEDA (N=auto).
# Simulations 1, 2 and 4 run with N=1 so the DB connection budget doesn't break them by accident.
workers:
	@test -n "$(N)" || { echo "usage: make workers N=1|2|3|auto"; exit 1; }
	@for ns_so in sqs-workers/billing-worker kafka-workers/analytics-worker; do \
	  if [ "$(N)" = auto ]; then kubectl -n $${ns_so%/*} annotate scaledobject $${ns_so#*/} autoscaling.keda.sh/paused-replicas-; \
	  else kubectl -n $${ns_so%/*} annotate scaledobject $${ns_so#*/} autoscaling.keda.sh/paused-replicas=$(N) --overwrite; fi; done

# Simulation 3: 2 api + 3 billing + 1 analytics pods = 6 pools. At 10 connections each that is 60
# against the 47 that non-superusers get: the last pods to start get few or none.
crowd:
	kubectl -n api patch hpa order-api -p '{"spec":{"minReplicas":2}}'
	kubectl -n sqs-workers annotate scaledobject billing-worker autoscaling.keda.sh/paused-replicas=3 --overwrite
	kubectl -n kafka-workers annotate scaledobject analytics-worker autoscaling.keda.sh/paused-replicas=1 --overwrite
	@echo "watch: kubectl get pods -A -l 'app in (order-api,billing-worker,analytics-worker)' -w"

# kong.yml needs: order-api's access public key, the staff access token (for Cognito's key id),
# and the browser origins allowed by CORS (the S3 website, and localhost:8000 for ui-local).
# The S3 website is optional (`-`): if the playground refuses a public bucket, Kong and the ALB
# still get built and the shop runs from make ui-local.
kong:
	-$(call init,50-ui) && $(TF) -chdir=infra/50-ui apply -input=false -auto-approve -var region=$(REGION)
	python3 scripts/render-kong.py --shop-pubkey keys/access.pub.pem \
	  --cors-origins "$$($(TF) -chdir=infra/50-ui output -raw website_url 2>/dev/null),http://localhost:8000" \
	  --cognito-issuer "$(call out,30-auth,issuer)" --cognito-token .logs/token-$(STAFF) \
	  --rate-per-second $(RATE) --policy $(RL_POLICY) --out kong/kong.yml

# Kong's config is baked into its user data: a new kong.yml replaces the 3 instances (~3 min).
edge: kong
	@test -s .logs/api-lb || { echo "no .logs/api-lb: run make deploy first"; exit 1; }
	$(call init,40-edge)
	$(TF) -chdir=infra/40-edge apply -input=false -auto-approve -var region=$(REGION) \
	  -var zone_id=$(call out,20-platform,zone_id) -var api_lb_hostname=$$(cat .logs/api-lb)
	@echo "Kong needs ~2 min to pull its image and pass health checks: watch the target group, then"
	@echo "  curl $$($(TF) -chdir=infra/40-edge output -raw alb_url)/products?limit=3"

ui-config:
	@jq -n --arg api "$(call out,40-edge,alb_url)" --arg dom "$(call out,30-auth,auth_domain)" \
	  --arg cid "$(call out,30-auth,ui_client_id)" \
	  '{apiBase: $$api, cognitoDomain: $$dom, cognitoClientId: $$cid, redirectUri: "http://localhost:8000/callback"}' \
	  > ui/shop/public/config.json
	@cat ui/shop/public/config.json

ui: ui-config
	cd ui/shop && npm ci --no-audit --no-fund && npx ng build
	aws s3 sync --delete ui/shop/dist/shop/browser s3://$(call out,50-ui,bucket)/
	@# index.html and config.json must never be cached: they change every deploy / every lab.
	aws s3 cp ui/shop/dist/shop/browser/index.html s3://$(call out,50-ui,bucket)/index.html --cache-control no-store
	@echo "shop: $(call out,50-ui,website_url)   (staff Cognito login: make ui-local)"

# Cognito only redirects to https:// or http://localhost, so staff sign-in runs from here.
ui-local: ui-config
	cd ui/shop && npm ci --no-audit --no-fund && npx ng serve --host 0.0.0.0 --port 8000

psql:
	TF=$(TF) scripts/psql.sh $(if $(SQL),-c "$(SQL)")

watch:
	watch -n 3 'kubectl get pods -A -l "app in (order-api,billing-worker,analytics-worker)" -o wide; echo; \
	  kubectl get hpa,scaledobject -A; echo; kubectl top pods -A 2>/dev/null | grep -E "NAME|order|billing|analytics"'

outputs:
	@for l in 10-eks 20-platform 30-auth 40-edge 50-ui; do echo "== $$l"; $(TF) -chdir=infra/$$l output 2>/dev/null; done

# Optional: the lab is wiped anyway. Reverse order; the NLB must go before EKS (it's in the VPC).
down:
	-kubectl -n api delete svc order-api --wait=true
	-$(TF) -chdir=infra/40-edge destroy -input=false -auto-approve -var zone_id=x -var api_lb_hostname=x
	-$(TF) -chdir=infra/50-ui destroy -input=false -auto-approve
	-$(TF) -chdir=infra/30-auth destroy -input=false -auto-approve
	-$(TF) -chdir=infra/20-platform destroy -input=false -auto-approve -var postgres_password=x -var shop_password=x
	@roles=$$($(TF) -chdir=infra/10-eks state list 2>/dev/null | grep -q '^aws_iam_role.cluster' && echo true || echo false); \
	$(TF) -chdir=infra/10-eks destroy -input=false -auto-approve -var cluster_name=$(CLUSTER) -var create_eks_roles=$$roles
