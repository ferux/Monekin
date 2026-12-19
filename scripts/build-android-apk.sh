#!/usr/bin/env bash
set -euo pipefail

github_api() {
  # The Flutter cache can have an isolated HOME. Use the existing gh login
  # only for these requests, without passing a token to the build.
  HOME="${MONEKIN_GH_HOME:-$HOME}" gh api --hostname github.com "$@"
}

if [[ ! -f pubspec.yaml ]] || ! command -v flutter >/dev/null; then
  echo 'Run from the Monekin project root with Flutter on PATH.' >&2
  exit 1
fi

if [[ ${GITHUB_ACTIONS:-} == true ]]; then
  run_number=${GITHUB_RUN_NUMBER:?Missing Android APK workflow run number}
else
  # GitHub assigns a unique number even when all jobs are skipped. Read only
  # this dispatch, since another local or remote build may start concurrently.
  endpoint=repos/ferux/Monekin/actions
  run_id=$(github_api --method POST \
    -H 'X-GitHub-Api-Version: 2026-03-10' \
    "$endpoint/workflows/android-apk.yml/dispatches" \
    -f ref=main -f 'inputs[reserve_only]=true' --jq '.workflow_run_id')

  if [[ ! $run_id =~ ^[1-9][0-9]*$ ]]; then
    echo 'GitHub did not return an Android APK reservation ID.' >&2
    exit 1
  fi

  run_number=$(github_api "$endpoint/runs/$run_id" --jq '.run_number')
fi

if [[ ! $run_number =~ ^[1-9][0-9]{0,9}$ ]]; then
  echo 'Invalid Android APK run number.' >&2
  exit 1
fi

# Three local builds were made outside Actions before workflow run 5.
version_code=$((run_number + 3))
if ((version_code < 8 || version_code > 2100000000)); then
  echo 'Android version code out of range. Check the workflow counter.' >&2
  exit 1
fi

args=(--build-number="$version_code")
if [[ ${GITHUB_ACTIONS:-} == true && ${GITHUB_REF_TYPE:-} == tag ]]; then
  args+=(--build-name="${GITHUB_REF_NAME#ferux-v}")
fi

echo "Android APK run #$run_number, versionCode $version_code"
flutter build apk --release "${args[@]}"

if [[ -n ${GITHUB_OUTPUT:-} ]]; then
  echo "version_code=$version_code" >> "$GITHUB_OUTPUT"
fi
