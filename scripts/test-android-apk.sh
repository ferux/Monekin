#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT

cat > "$test_dir/gh" <<'MOCK'
#!/usr/bin/env bash
set -eu
[[ $HOME == "$MOCK_DIR/login" ]] || exit 1
case " $* " in
  *' repos/ferux/Monekin/actions/workflows/android-apk.yml/dispatches '*)
    echo dispatch >> "$MOCK_DIR/gh.calls"
    [[ "$*" == *'ref=main'* && "$*" == *'inputs[reserve_only]=true'* ]] || exit 1
    [[ "$*" == *'.workflow_run_id'* && ${FAIL_AT:-} != dispatch ]] || exit 1
    echo "${RUN_ID-12345678901}"
    ;;
  *' repos/ferux/Monekin/actions/runs/12345678901 '*)
    echo lookup >> "$MOCK_DIR/gh.calls"
    [[ "$*" == *'.run_number'* && ${FAIL_AT:-} != lookup ]] || exit 1
    echo "${RUN_NUMBER-6}"
    ;;
  *)
    echo "Unexpected gh invocation: $*" >&2
    exit 1
    ;;
esac
MOCK

cat > "$test_dir/flutter" <<'MOCK'
#!/usr/bin/env bash
[[ $HOME == "$MOCK_DIR/cache" ]] || exit 1
echo "$*" >> "$MOCK_DIR/flutter.calls"
MOCK
chmod +x "$test_dir/gh" "$test_dir/flutter"

run_build() {
  : > "$test_dir/flutter.calls"
  : > "$test_dir/gh.calls"
  : > "$test_dir/outputs"
  env -i PATH="$test_dir:$PATH" MOCK_DIR="$test_dir" CI=true \
    GITHUB_OUTPUT="$test_dir/outputs" \
    HOME="$test_dir/cache" MONEKIN_GH_HOME="$test_dir/login" "$@" scripts/build-android-apk.sh
}

expect_build() {
  local code=$1 version=$2
  shift 2
  local expected="build apk --release --build-number=$code"
  if [[ -n $version ]]; then
    expected+=" --build-name=$version"
  fi

  diff -u <(echo "version_code=$code") "$test_dir/outputs"
  diff -u <(echo "$expected") "$test_dir/flutter.calls"
  diff -u <(for call in "$@"; do echo "$call"; done) "$test_dir/gh.calls"
}

expect_failure() {
  if run_build "$@" > /dev/null 2>&1 || [[ -s "$test_dir/flutter.calls" ]]; then
    echo "Expected failure before building with $*" >&2
    exit 1
  fi
}

run_build GITHUB_ACTIONS=true GITHUB_RUN_NUMBER=5 GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main
expect_build 8 ''

# A local build may have CI=true in the isolated Flutter environment.
run_build GITHUB_RUN_NUMBER=5 GITHUB_REF_TYPE=tag GITHUB_REF_NAME=ferux-v11.0.1
expect_build 9 '' dispatch lookup

run_build GITHUB_ACTIONS=true GITHUB_RUN_NUMBER=7 GITHUB_REF_TYPE=tag GITHUB_REF_NAME=ferux-v11.0.1
expect_build 10 '11.0.1'

expect_failure FAIL_AT=dispatch
expect_failure FAIL_AT=lookup
expect_failure RUN_ID=null
expect_failure RUN_NUMBER=4
expect_failure RUN_NUMBER=invalid
expect_failure GITHUB_ACTIONS=true GITHUB_RUN_NUMBER=2100000000
echo 'Android APK build tests passed'
