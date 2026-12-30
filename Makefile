EXTENSION = pg_lag_cause
DATA      = pg_lag_cause--0.2.0.sql pg_lag_cause--0.1.0--0.2.0.sql previous/pg_lag_cause--0.1.0.sql
PGFILEDESC = "pg_lag_cause - why is the standby behind?"

PG_CONFIG = pg_config
PGXS := $(shell $(PG_CONFIG) --pgxs)
include $(PGXS)

TESTDB ?= postgres
PG ?= 18

prove:
	pg_prove --dbname $(TESTDB) test/*.sql

lint:
	./scripts/lint.sh

check-contract:
	./scripts/check-contract.sh

scenarios:
	./ci/scenarios.sh $(PG)

defects:
	./scripts/check-defects.sh $(PG)

bench-overhead:
	./scripts/bench-overhead.sh --force $(if $(N),--repeat=$(N),)

check-upgrade:
	./scripts/check-upgrade.sh

check-uninstall:
	./scripts/check-uninstall.sh

.PHONY: prove lint check-contract scenarios defects bench-overhead check-upgrade check-uninstall
