SHELL := /bin/bash

VENV := .venv
COMPOSE ?= docker compose -f compose.yml
DBT := uv run dbt
DBT_FLAGS := --profiles-dir .
REPORTS := daily_event_counts january_events purchase_order_details top_customers

.PHONY: help up down restart logs install upload run test build rebuild load load-batch demo history query all docs trino-up trino-down trino-logs trino-shell clean

help:
	@printf "Targets:\n"
	@printf "  make up          - start RustFS (S3) + Iceberg REST + Trino\n"
	@printf "  make down        - stop local services\n"
	@printf "  make restart     - restart local services\n"
	@printf "  make logs        - follow docker compose logs\n"
	@printf "  make install     - install Python deps (dbt-core, dbt-trino) via uv\n"
	@printf "  make upload      - sync seed/data/raw/ into s3://raw (vendor files, as-is)\n"
	@printf "  make run         - build bronze -> silver -> gold\n"
	@printf "  make test        - run dbt data tests\n"
	@printf "  make build       - ingest s3://raw -> bronze -> silver -> gold + tests\n"
	@printf "  make rebuild     - build with --full-refresh (resets bronze history)\n"
	@printf "  make load        - bronze + silver only (no gold, no tests)\n"
	@printf "  make load-batch DATE=YYYY-MM-DD - build using deliveries up to DATE only\n"
	@printf "  make demo        - empty s3://raw, drop each delivery in turn, print history\n"
	@printf "  make history     - print Iceberg snapshots, time travel, SCD2 history\n"
	@printf "  make query       - print each gold view via the Trino CLI\n"
	@printf "  make all         - up + build + query\n"
	@printf "  make docs        - generate and serve dbt docs\n"
	@printf "  make trino-up    - start Trino service\n"
	@printf "  make trino-down  - stop Trino service\n"
	@printf "  make trino-logs  - follow Trino logs\n"
	@printf "  make trino-shell - open Trino CLI shell\n"
	@printf "  make clean       - remove dbt artifacts and Python caches\n"

up:
	$(COMPOSE) up -d

down:
	$(COMPOSE) down --remove-orphans

restart: down up

logs:
	$(COMPOSE) logs -f

install:
	uv sync

upload:
	$(COMPOSE) run --rm s3-init

run: install
	$(DBT) run $(DBT_FLAGS)

test: install
	$(DBT) test $(DBT_FLAGS)

build: install
	$(DBT) build $(DBT_FLAGS)

rebuild: install
	$(DBT) build --full-refresh $(DBT_FLAGS)

load: install
	$(DBT) run --select bronze silver $(DBT_FLAGS)

load-batch: install
	@test -n "$(DATE)" || (echo "usage: make load-batch DATE=2026-01-21"; exit 1)
	$(DBT) build --vars '{load_date: "$(DATE)"}' $(DBT_FLAGS)

demo: install
	uv run python scripts/incremental_demo.py

history: install
	uv run python scripts/incremental_demo.py --history

query:
	@for m in $(REPORTS); do \
		echo "== iceberg.gold.$$m"; \
		$(COMPOSE) exec -T trino trino --output-format ALIGNED --execute "SELECT * FROM iceberg.gold.$$m" 2>/dev/null || exit 1; \
		echo; \
	done

all: up build query

docs: install
	$(DBT) docs generate $(DBT_FLAGS)
	$(DBT) docs serve $(DBT_FLAGS)

trino-up:
	$(COMPOSE) up -d trino

trino-down:
	$(COMPOSE) stop trino

trino-logs:
	$(COMPOSE) logs -f trino

trino-shell: trino-up
	$(COMPOSE) exec -T trino trino --server localhost:8080 --catalog iceberg --schema silver

clean:
	rm -rf target dbt_packages logs __pycache__ */__pycache__ .pytest_cache
