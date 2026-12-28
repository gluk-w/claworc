# Load .env.development defaults, then .env for personal overrides
include .env.development
-include .env
export

AGENT_IMAGE := claworc/openclaw
HERMES_IMAGE := claworc/hermes
NANOCLAW_IMAGE := claworc/nanoclaw
STABLE_IMAGE := glukw/claworc-stable
STABLE_MIRROR_IMAGE := claworc/openclaw-stable
STABLE_VERSION_URL := https://registry.npmjs.org/-/package/openclaw/dist-tags
STABLE_DIST_TAG := extended-stable
BROWSER_BASE_IMAGE := claworc/base-browser
BROWSER_CHROMIUM_IMAGE := claworc/chromium-browser
BROWSER_CHROME_IMAGE := claworc/chrome-browser
BROWSER_BRAVE_IMAGE := claworc/brave-browser
# Legacy aliases retained for targets that still use the old naming below.
AGENT_BASE_IMAGE := $(BROWSER_BASE_IMAGE)
AGENT_IMAGE_NAME := chromium-browser
DASHBOARD_IMAGE := claworc/claworc
TAG := latest
PLATFORMS := linux/amd64,linux/arm64
NATIVE_ARCH := $(shell uname -m | sed 's/x86_64/amd64/')

CACHE_ARGS ?=

KUBECONFIG := ../kubeconfig
HELM_RELEASE := claworc
HELM_NAMESPACE := claworc

.PHONY: agent agent-ci agent-base agent-base-china agent-build agent-test agent-instance-test agent-shim-test agent-push agent-exec agent-stable agent-stable-ci dashboard docker-prune release \
	helm-install helm-upgrade helm-uninstall helm-template install-dev dev \
	pull-agent local-build local-up local-down local-logs local-clean control-plane \
	ssh-integration-test ssh-file-integration-test test-integration-backend extract-models test \
	models openai-models codex-models codex-login \
	worker-deploy worker-test worker-build-models site-dev site-build site-deploy \
	e2e e2e-debug e2e-install \
	migration migration-check

agent: agent-base agent-push

# CI entry point: build base image, build all variants locally, run vitest
# against the loaded images, and only push if tests pass. Used by
# .github/workflows/agent.yml on the main branch.
agent-ci: agent-base agent-build agent-test agent-push
	@echo "Agent images built, tested, and pushed."

agent-base:
	@echo "Building and pushing browser-base image..."
	docker buildx build --platform $(PLATFORMS) $(CACHE_ARGS) -t $(BROWSER_BASE_IMAGE):$(TAG) -f agent/browser/Dockerfile.base --push agent/browser/

agent-base-china:
	@echo "Building and pushing browser-base image (China mirrors)..."
	docker buildx build --platform $(PLATFORMS) $(CACHE_ARGS) --build-arg USE_CHINA_MIRRORS=true -t $(BROWSER_BASE_IMAGE):$(TAG) -f agent/browser/Dockerfile.base --push agent/browser/

agent-build:
	@echo "Building images locally (agent + browser variants)..."
	docker buildx build --platform linux/$(NATIVE_ARCH) $(CACHE_ARGS) -t $(AGENT_IMAGE):$(TAG) -f agent/openclaw/Dockerfile --load agent/openclaw/
	docker buildx build --platform linux/$(NATIVE_ARCH) $(CACHE_ARGS) -t $(HERMES_IMAGE):$(TAG) -f agent/hermes/Dockerfile --load agent/hermes/
	docker buildx build --platform linux/$(NATIVE_ARCH) $(CACHE_ARGS) -t $(NANOCLAW_IMAGE):$(TAG) -f agent/nanoclaw/Dockerfile --load agent/nanoclaw/
	docker buildx build --platform linux/$(NATIVE_ARCH) $(CACHE_ARGS) --build-arg BASE_IMAGE=$(BROWSER_BASE_IMAGE):$(TAG) -t $(BROWSER_CHROMIUM_IMAGE):$(TAG) -f agent/browser/Dockerfile.chromium --load agent/browser/
	docker buildx build --platform linux/amd64 $(CACHE_ARGS) --build-arg BASE_IMAGE=$(BROWSER_BASE_IMAGE):$(TAG) -t $(BROWSER_CHROME_IMAGE):$(TAG) -f agent/browser/Dockerfile.chrome --load agent/browser/
	docker buildx build --platform linux/amd64 $(CACHE_ARGS) --build-arg BASE_IMAGE=$(BROWSER_BASE_IMAGE):$(TAG) -t $(BROWSER_BRAVE_IMAGE):$(TAG) -f agent/browser/Dockerfile.brave --load agent/browser/

# PR check: build only the instance image (it is FROM debian directly and does
# not depend on the pushed browser-base image) and run the OpenClaw suite
# against it. No registry push, so it is safe to run on pull requests. Catches
# upstream OpenClaw breakage — Node engine bumps, config-schema tightening,
# retired model ids — before it reaches the nightly publish job.
agent-instance-test:
	@echo "Building $(AGENT_IMAGE):$(TAG) for PR verification (no push)..."
	docker buildx build --platform linux/$(NATIVE_ARCH) $(CACHE_ARGS) -t $(AGENT_IMAGE):$(TAG) -f agent/openclaw/Dockerfile --load agent/openclaw/
	cd agent/tests && AGENT_INSTANCE_TEST_IMAGE=$(AGENT_IMAGE):$(TAG) npm run test -- openclaw.test.ts

# PR check for the shim-contract images (docs/shim.md). Both are FROM debian
# directly (no pushed base image), so they can be built and tested on pull
# requests without registry access. Runs the per-image suites plus the
# env-var propagation suite (the shim verbs are exec'd over SSH, so that
# path matters for them). Kept separate from agent-instance-test so the
# OpenClaw gate's signal and duration are unchanged.
agent-shim-test:
	@echo "Building $(HERMES_IMAGE):$(TAG) and $(NANOCLAW_IMAGE):$(TAG) for PR verification (no push)..."
	docker buildx build --platform linux/$(NATIVE_ARCH) $(CACHE_ARGS) -t $(HERMES_IMAGE):$(TAG) -f agent/hermes/Dockerfile --load agent/hermes/
	docker buildx build --platform linux/$(NATIVE_ARCH) $(CACHE_ARGS) -t $(NANOCLAW_IMAGE):$(TAG) -f agent/nanoclaw/Dockerfile --load agent/nanoclaw/
	cd agent/tests && AGENT_HERMES_TEST_IMAGE=$(HERMES_IMAGE):$(TAG) \
		AGENT_NANOCLAW_TEST_IMAGE=$(NANOCLAW_IMAGE):$(TAG) \
		npm run test -- hermes.test.ts nanoclaw.test.ts env-vars.test.ts

agent-test:
	cd agent/tests && AGENT_INSTANCE_TEST_IMAGE=$(AGENT_IMAGE):$(TAG) \
		AGENT_HERMES_TEST_IMAGE=$(HERMES_IMAGE):$(TAG) \
		AGENT_NANOCLAW_TEST_IMAGE=$(NANOCLAW_IMAGE):$(TAG) \
		AGENT_TEST_IMAGE=$(BROWSER_CHROMIUM_IMAGE):$(TAG) \
		AGENT_CHROME_TEST_IMAGE=$(BROWSER_CHROME_IMAGE):$(TAG) \
		AGENT_BRAVE_TEST_IMAGE=$(BROWSER_BRAVE_IMAGE):$(TAG) \
		npm run test


agent-push:
	@echo "Pushing all agent + browser images in parallel..."
	@pids=""; \
	docker buildx build --platform $(PLATFORMS) $(CACHE_ARGS) -t $(AGENT_IMAGE):$(TAG) -f agent/openclaw/Dockerfile --push agent/openclaw/ & pids="$$pids $$!"; \
	docker buildx build --platform $(PLATFORMS) $(CACHE_ARGS) -t $(HERMES_IMAGE):$(TAG) -f agent/hermes/Dockerfile --push agent/hermes/ & pids="$$pids $$!"; \
	docker buildx build --platform $(PLATFORMS) $(CACHE_ARGS) -t $(NANOCLAW_IMAGE):$(TAG) -f agent/nanoclaw/Dockerfile --push agent/nanoclaw/ & pids="$$pids $$!"; \
	docker buildx build --platform $(PLATFORMS) $(CACHE_ARGS) --build-arg BASE_IMAGE=$(BROWSER_BASE_IMAGE):$(TAG) -t $(BROWSER_CHROMIUM_IMAGE):$(TAG) -f agent/browser/Dockerfile.chromium --push agent/browser/ & pids="$$pids $$!"; \
	docker buildx build --platform linux/amd64 $(CACHE_ARGS) --build-arg BASE_IMAGE=$(BROWSER_BASE_IMAGE):$(TAG) -t $(BROWSER_CHROME_IMAGE):$(TAG) -f agent/browser/Dockerfile.chrome --push agent/browser/ & pids="$$pids $$!"; \
	docker buildx build --platform linux/amd64 $(CACHE_ARGS) --build-arg BASE_IMAGE=$(BROWSER_BASE_IMAGE):$(TAG) -t $(BROWSER_BRAVE_IMAGE):$(TAG) -f agent/browser/Dockerfile.brave --push agent/browser/ & pids="$$pids $$!"; \
	rc=0; for p in $$pids; do wait $$p || rc=1; done; \
	if [ $$rc -ne 0 ]; then echo "ERROR: at least one image failed to build or push (see log above)" >&2; fi; \
	exit $$rc

# Nightly stable agent image: same Dockerfile as claworc/openclaw, but pins
# OpenClaw to the version of its npm extended-stable dist-tag. Resolved at build
# time so the image content only changes when upstream moves the tag.
agent-stable:
	@echo "Resolving OpenClaw $(STABLE_DIST_TAG) version from $(STABLE_VERSION_URL)..."
	$(eval OPENCLAW_VERSION := $(shell curl -fsSL $(STABLE_VERSION_URL) | python3 -c 'import sys,json; print(json.load(sys.stdin)["$(STABLE_DIST_TAG)"])'))
	@test -n "$(OPENCLAW_VERSION)" || (echo "Failed to resolve stable OpenClaw version" && exit 1)
	@echo "Building $(STABLE_IMAGE) with openclaw@$(OPENCLAW_VERSION)..."
	docker buildx build --platform $(PLATFORMS) $(CACHE_ARGS) \
		--build-arg OPENCLAW_VERSION=$(OPENCLAW_VERSION) \
		-t $(STABLE_IMAGE):$(TAG) \
		-t $(STABLE_IMAGE):$(OPENCLAW_VERSION) \
		-t $(STABLE_MIRROR_IMAGE):$(TAG) \
		-t $(STABLE_MIRROR_IMAGE):$(OPENCLAW_VERSION) \
		-f agent/openclaw/Dockerfile --push agent/openclaw/

# CI variant: build single-arch first and run the OpenClaw test suite against
# the pinned image, only push multi-arch if tests pass.
agent-stable-ci:
	@echo "Resolving OpenClaw $(STABLE_DIST_TAG) version from $(STABLE_VERSION_URL)..."
	$(eval OPENCLAW_VERSION := $(shell curl -fsSL $(STABLE_VERSION_URL) | python3 -c 'import sys,json; print(json.load(sys.stdin)["$(STABLE_DIST_TAG)"])'))
	@test -n "$(OPENCLAW_VERSION)" || (echo "Failed to resolve stable OpenClaw version" && exit 1)
	@echo "Building+loading $(STABLE_IMAGE):test (openclaw@$(OPENCLAW_VERSION))..."
	docker buildx build --platform linux/$(NATIVE_ARCH) $(CACHE_ARGS) \
		--build-arg OPENCLAW_VERSION=$(OPENCLAW_VERSION) \
		-t $(STABLE_IMAGE):test -f agent/openclaw/Dockerfile --load agent/openclaw/
	cd agent/tests && AGENT_INSTANCE_TEST_IMAGE=$(STABLE_IMAGE):test npm run test -- openclaw.test.ts
	@echo "Pushing multi-arch $(STABLE_IMAGE) + $(STABLE_MIRROR_IMAGE) :$(TAG) and :$(OPENCLAW_VERSION)..."
	docker buildx build --platform $(PLATFORMS) $(CACHE_ARGS) \
		--build-arg OPENCLAW_VERSION=$(OPENCLAW_VERSION) \
		-t $(STABLE_IMAGE):$(TAG) \
		-t $(STABLE_IMAGE):$(OPENCLAW_VERSION) \
		-t $(STABLE_MIRROR_IMAGE):$(TAG) \
		-t $(STABLE_MIRROR_IMAGE):$(OPENCLAW_VERSION) \
		-f agent/openclaw/Dockerfile --push agent/openclaw/

AGENT_CONTAINER := claworc-agent-exec
AGENT_SSH_PORT := 2222

agent-exec:
	@echo "Stopping existing container (if any)..."
	@-docker rm -f $(AGENT_CONTAINER) 2>/dev/null || true
	@echo "Starting $(AGENT_IMAGE_NAME):test in background..."
	docker run -d --name $(AGENT_CONTAINER) -p $(AGENT_SSH_PORT):22 $(AGENT_IMAGE_NAME):test
	@echo "Installing SSH public key..."
	@docker exec $(AGENT_CONTAINER) bash -c 'mkdir -p /root/.ssh && chmod 700 /root/.ssh'
	@docker cp $(CURDIR)/ssh_key.pub $(AGENT_CONTAINER):/root/.ssh/authorized_keys
	@docker exec $(AGENT_CONTAINER) chown root:root /root/.ssh/authorized_keys
	@docker exec $(AGENT_CONTAINER) chmod 600 /root/.ssh/authorized_keys
	# @docker exec openclaw config set gateway.auth.token the-token-does-not-matter
	@echo ""
	@echo "=== Container Running ==="
	@echo "  Name:  $(AGENT_CONTAINER)"
	@echo "  Image: $(AGENT_IMAGE_NAME):test"
	@echo ""
	@echo "=== SSH Access ==="
	@echo "  ssh -i ./ssh_key -o StrictHostKeyChecking=no -p $(AGENT_SSH_PORT) root@localhost"
	@echo ""
	@echo "  Or exec directly:"
	@echo "  docker exec -it $(AGENT_CONTAINER) bash"

control-plane:
	docker buildx build --platform $(PLATFORMS) $(CACHE_ARGS) -t $(DASHBOARD_IMAGE):$(TAG) --push control-plane/

release: agent control-plane
	@echo "Released $(AGENT_IMAGE):$(TAG) and $(DASHBOARD_IMAGE):$(TAG)"

docker-prune:
	docker system prune -af

helm-install:
	helm install $(HELM_RELEASE) helm/ --namespace $(HELM_NAMESPACE) --create-namespace --kubeconfig $(KUBECONFIG)

helm-upgrade:
	helm upgrade $(HELM_RELEASE) helm/ --namespace $(HELM_NAMESPACE) --kubeconfig $(KUBECONFIG)

helm-uninstall:
	helm uninstall $(HELM_RELEASE) --namespace $(HELM_NAMESPACE) --kubeconfig $(KUBECONFIG)

helm-template:
	helm template $(HELM_RELEASE) helm/ --namespace $(HELM_NAMESPACE) --kubeconfig $(KUBECONFIG)

install-test:
	@echo "Installing test dependencies (npm)"
	@cd agent/tests && npm install

install-dev: install-test
	@echo "Installing development dependencies..."
	@echo "Installing Go dependencies..."
	@cd control-plane && go mod download
	@echo "Installing air (live-reload)..."
	@go install github.com/air-verse/air@latest
	@echo "Installing goreman (process manager)..."
	@go install github.com/mattn/goreman@latest
	@echo "Installing frontend dependencies (npm)..."
	@cd control-plane/frontend && npm install
	@echo "All dependencies installed successfully!"

dev:
	@echo "=== Development Config ==="
	@echo "  DATA_PATH: $(CLAWORC_DATA_PATH)"
	@echo ""
	@echo "Control plane: http://localhost:8173"
	@echo "Frontend:      http://localhost:5173"
	@echo ""
	CLAWORC_PORT=8173 CLAWORC_AUTH_DISABLED=true CLAWORC_LLM_RESPONSE_LOG=$(CURDIR)/llm-responses.log CLAWORC_ALLOWED_HOST_MOUNTS=/tmp,~/ goreman -set-ports=false start

ssh-integration-test:
	docker build -f agent/openclaw/Dockerfile -t claworc-agent:local agent/openclaw/
	cd control-plane && go test -tags docker_integration -v -timeout 300s ./internal/sshproxy/ -run TestIntegration

ssh-file-integration-test:
	docker build -f agent/openclaw/Dockerfile -t claworc-agent:local agent/openclaw/
	cd agent/tests && npm run test:ssh -- --testPathPattern file.test

test-integration-backend:
	cd control-plane && CLAWORC_INTERNAL_PROXY_PORT=40001 go test -tags docker_integration -v -timeout 600s -count=1 \
		./internal/handlers/ -run TestIntegration

e2e-install:
	cd e2e && npm install && npx playwright install --with-deps chromium

e2e:
	./e2e/run.sh $(KUBECONFIG)

e2e-debug:
	E2E_KEEP=1 ./e2e/run.sh $(KUBECONFIG)

test:
	cd control-plane && go test ./internal/...

# Ask the migration-author Claude Code subagent to author the next
# versioned Go migration based on the diff between the current GORM
# models in control-plane/internal/database/models.go and the schema
# produced by replaying all existing migrations. The subagent picks the
# file name from what changed. See docs/migrations.md.
migration:
	@command -v claude >/dev/null 2>&1 || { echo "error: 'claude' CLI not found in PATH"; exit 1; }
	claude -p --agent migration-author "Generate the next versioned Go migration based on current GORM model changes. Follow your agent instructions exactly."

# Apply all migrations against a fresh in-memory SQLite database and
# assert the resulting schema covers every model. CI runs this on every
# PR. Developers run it locally to confirm a new migration closes a
# drift introduced by editing models.go.
migration-check:
	cd control-plane && go run ./cmd/migrationcheck

extract-models:
	python3 scripts/extract_models.py

# Refresh the whole model catalog. Walks every source in turn, prompting for
# each credential — press Enter to skip a source. Credentials already in the
# environment are used without prompting, so this also runs unattended.
models:
	@./scripts/refresh_models.sh

# Refresh the `openai` rows of models.csv from GET /v1/models. Reads
# $$OPENAI_API_KEY unless a key is passed: make openai-models ARGS='sk-...'
openai-models:
	uv run scripts/openai_to_csv.py openai $(ARGS)

# Refresh the `openai-codex` rows by probing which model slugs a ChatGPT
# account actually accepts. Signs in through the Codex CLI if needed, then
# reads the token out of auth.json — it is never passed on the command line,
# so it cannot leak into shell history or the process table.
#   make codex-models
#   make codex-models ARGS='--dry-run'
codex-models: codex-login
	uv run scripts/openai_to_csv.py openai-codex $(ARGS)

codex-login:
	@command -v codex >/dev/null 2>&1 || { \
		echo "error: 'codex' CLI not found in PATH; install it with 'npm i -g @openai/codex'"; \
		exit 1; \
	}
	@codex login status >/dev/null 2>&1 || codex login

worker-build-models:
	cd website/worker && node build-models.mjs

worker-deploy: worker-build-models
	cd website/worker && npx wrangler deploy

worker-test:
	# npm ci, not npm install: install re-resolves and can silently pick up a
	# floating peer that the lockfile never sanctioned. That is how this target
	# broke — wrangler's peerOptional @cloudflare/workers-types drifted ahead of
	# the pinned major and every run started failing with ERESOLVE.
	cd website/worker && npm ci && npx vitest run

# Astro marketing site (claworc.com). Deployed as a Cloudflare Worker via
# website/wrangler.toml — independent of website/worker/ (the providers API).
site-dev:
	cd website && npm install && npx astro dev

site-build:
	cd website && npm install && npx astro build

site-deploy:
	cd website && npm install && npx astro build && npx wrangler deploy
