# Repeat the native severe comparison

Use one dedicated Ubuntu 24.04 x86-64 runner or a quiescent equivalent Linux host. Run the two arms sequentially in one job. For a replication run, reverse the arm order and keep the seed and workload fixed. Allocate 45 minutes for two 200-text-per-direction trials and 65 minutes for four. Bootstrap or download the API and crypto binaries before the measurement job. Give Docker access to `CAP_NET_ADMIN` in the two disposable proxy containers. The host needs free TCP ports 5090, 15990, 15991 and the configured PostgreSQL and Mailpit ports. Give the job a unique Compose name and bridge that does not overlap another network. Keep other builds, emulators and workloads off the measurement host. Capture host load throughout both arms.

Use the setup from the `binaries` and `netem` jobs in `.github/workflows/local.yml` with a full-history candidate checkout. Extract one `netem-runtime` artifact into the checkout. Use the same `dotnet`, Rust debug binaries, Dart SDK, Pub cache, TLS fixture and locally built netem proxy image throughout. The two named commits below differ in the Dart delivery pump. The baseline already contains the same timing probes as the candidate. A later combined candidate needs its own matched baseline with all other runtime changes present in both arms.

Run the following Bash from the root of a disposable checkout. A GitHub Actions step can pass `RUNNER_TEMP` directly. `ARM_ORDER='candidate baseline'` repeats in reverse order and writes to a fresh directory. Set `SEED=7` or `SEED=19` for additional pairs.

```bash
set -euo pipefail
umask 077
: "${RUNNER_TEMP:?Use a dedicated artifact directory outside the checkout}"
export COMPOSE_PROJECT_NAME="securemesh_native_pair_${GITHUB_RUN_ID:-$$}_${GITHUB_RUN_ATTEMPT:-1}"
export DOTNET_PROCESSOR_COUNT=2
results=$(mktemp -d "$RUNNER_TEMP/severe-pair.XXXXXX")
baseline=26097cb3c67b9b5799d1985d8be0c9dc45bfe974
candidate=a10e3e8b267c4f20c15db9c93402226740b3cdc4
seed=${SEED:-41}
case "$seed" in 7|19|41) ;; *) exit 2 ;; esac
trial="reports/evidence/native-netem-severe-$seed-200.json"

compose=(docker compose -f docker-compose.yml -f compose.chaos.yml --profile mail)
vmstat -w -t 10 > "$results/host-vmstat.txt" &
sampling_pid=$!
cleanup() {
  kill "$sampling_pid" 2>/dev/null || :
  "${compose[@]}" down --volumes
}
trap cleanup EXIT

bash scripts/bootstrap.sh --services-only
bash scripts/install-flutter.sh
"${compose[@]}" build netem-a
docker image inspect --format '{{.Id}}' securemesh-netem:local > "$results/netem-image-id"
uname -a > "$results/kernel.txt"
.local/flutter/bin/dart --version > "$results/dart-version.txt" 2>&1
sha256sum src/SecureMesh.Api/bin/Debug/net10.0/SecureMesh.Api.dll \
  src/crypto_core/target/debug/libsecuremesh_crypto.so \
  src/crypto_core/target/debug/securemesh-crypto > "$results/binaries.sha256"

result=0
read -r -a order <<< "${ARM_ORDER:-baseline candidate}"
for arm in "${order[@]}"; do
  case "$arm" in
    baseline) ref=$baseline ;;
    candidate) ref=$candidate ;;
    *) exit 2 ;;
  esac
  git switch --detach "$ref"
  printf '%s\n' "$ref" > "$results/$arm-revision"
  "${compose[@]}" down --volumes
  "${compose[@]}" up --wait -d db mailpit
  rm -f "$trial"
  date -u +%FT%TZ > "$results/$arm-start-utc"
  status=0
  .local/venv/bin/python tests/chaos-2g/native_run.py \
    --profile severe --seeds "$seed" --count 200 > "$results/$arm.log" 2>&1 || status=$?
  date -u +%FT%TZ > "$results/$arm-end-utc"
  printf '%s\n' "$status" > "$results/$arm-exit"
  if [[ -f $trial ]]; then mv "$trial" "$results/$arm.json"; fi
  git restore --source=HEAD --worktree -- "$trial"
  if [[ $status != 0 ]]; then result=1; fi
done

git switch --detach "$candidate"
printf 'Trial artifacts are in %s\n' "$results"
exit "$result"
```

Upload the artifact directory even when a trial fails. The acceptance check is zero missing and duplicate IDs, exit 0 and 400 records per arm. Report each arm’s p50/p95/p99, queue-commit to dispatch-check p95, shaped packets and byte counts with the host sample. Check that the library, API, trial harness and netem image fingerprints pair as expected. Keep separate results for seed and arm order. The severe profile requires eventual unique delivery. Its historical tail latency is a reference for the performance comparison. The normal-link check uses `tests/chaos-2g/native_run.py --profile gprs --seeds 7,19,41 --count 200` and a 15 s warm p95 limit for each seed.
