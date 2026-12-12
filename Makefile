.PHONY: bootstrap demo smoke verify down crypto seed-demo build-linux client network-gprs network-severe native-network-gprs native-network-severe native-cursor-recovery restore-v2 enrollment-quota onboarding-recovery gui-smoke gui-pending-smoke gui-onboarding-recovery
bootstrap:
	bash scripts/bootstrap.sh
demo:
	bash scripts/demo.sh
crypto:
	python3 tests/crypto/process_spike.py
	python3 tests/crypto/message_actions_crash.py
	python3 tests/crypto/message_action_boundaries.py
	python3 tests/crypto/device_roster.py
seed-demo:
	.local/venv/bin/python scripts/seed_demo.py
build-linux:
	bash scripts/build-linux.sh
client:
	bash scripts/client.sh
network-gprs:
	.local/venv/bin/python tests/chaos-2g/run.py --profile gprs --seeds 7,19,41 --count 200
network-severe:
	.local/venv/bin/python tests/chaos-2g/run.py --profile severe --seeds 7,19,41 --count 200
native-network-gprs native-network-severe:
	@status=0; for seed in 7 19 41; do \
		.local/venv/bin/python tests/chaos-2g/native_run.py --profile $(@:native-network-%=%) --seeds "$$seed" --count 200 || status=1; \
	done; exit $$status
native-cursor-recovery:
	.local/venv/bin/python tests/integration/native_cursor_recovery.py
restore-v2:
	.local/venv/bin/python tests/integration/restore_v2.py
enrollment-quota:
	.local/venv/bin/python tests/integration/enrollment_quota.py
onboarding-recovery:
	.local/venv/bin/python tests/integration/onboarding_recovery.py
gui-smoke:
	.local/venv/bin/python tests/gui/native_v2.py --script tests/gui/v2_scenario.json
gui-pending-smoke:
	.local/venv/bin/python tests/gui/native_v2.py --script tests/gui/v2_pending_scenario.json
gui-onboarding-recovery:
	.local/venv/bin/python tests/gui/onboarding_resume.py --script tests/gui/v2_resume_scenario.json
smoke:
	python3 tests/integration/smoke.py
	.local/venv/bin/python tests/integration/delivery.py
verify:
	bash scripts/verify.sh
down:
	bash scripts/down.sh

.PHONY: owner-dashboard
owner-dashboard:
	python3 tools/owner_dashboard.py

.PHONY: verify-call-relay
verify-call-relay:
	bash scripts/verify-call-relay.sh
