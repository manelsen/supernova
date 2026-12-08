.PHONY: help configure up up-build down logs rebuild test test-only arquitetura coverage check-config clean restart

COMPOSE_FILE := -f docker-compose.yml

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*##' $(MAKEFILE_LIST) | sort | awk -F: '{printf "%-12s %s\n", $$1, $$3}'

configure: ## Answer the installer's questions here: writes supernova.yaml and .env (servers: docs/operations/INSTALAR.md)
	SUPERNOVA_INSTALAR_DIR=$(CURDIR) gleam run -m supernova/instalacao_main

up: ## Start services without rebuilding
	docker compose $(COMPOSE_FILE) up -d

up-build: ## Start services, always rebuild first
	docker compose $(COMPOSE_FILE) up --build -d

down: ## Stop and remove services
	docker compose $(COMPOSE_FILE) down

logs: ## Tail logs from supernova container
	docker compose $(COMPOSE_FILE) logs -f

rebuild: ## Rebuild image without starting
	docker compose $(COMPOSE_FILE) build supernova

test: ## Run test suite
	gleam test

coverage: ## Run the whole suite once, instrumented, with the line coverage gate (minimum 79%)
	gleam build
	./scripts/coverage/line_coverage.escript --threshold 79

arquitetura: ## Check the hexagonal architecture rules: purity of the core and dependencies between layers
	gleam build
	./scripts/test_modules.escript test/architecture
	@echo "Exceptions left in scripts/arquitetura/excecoes.txt:"
	@grep -o '^R[12]' scripts/arquitetura/excecoes.txt | sort | uniq -c

test-only: ## Run only some test modules, e.g. make test-only T="test/self/drift_apply_test.gleam test/sim"
	gleam build
	./scripts/test_modules.escript $(T)

check-config: ## Validate supernova.yaml and report issues
	gleam run -m supernova/check_config_main -- supernova.yaml

restart: ## Restart the container
	docker compose $(COMPOSE_FILE) restart supernova

clean: ## Remove containers and volumes
	docker compose $(COMPOSE_FILE) down -v
