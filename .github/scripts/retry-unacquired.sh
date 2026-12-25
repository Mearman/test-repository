#!/usr/bin/env bash
# Queues again the jobs of attempt $ATTEMPT of run $RUN_ID of $REPO that no runner took.
#
# With $TAG set, the run is the $TRY-th that builds the assets of that release, and this starts the next one, which builds only what the release still lacks. It does so even if other jobs failed too, since the release stays unpublished until it is complete.
#
# Otherwise the run is of CI, and its failed jobs are run again, but only when nothing else failed in it, since it could not pass, and only while it is the newest run of its branch.
set -euo pipefail
: "${REPO:?}" "${RUN_ID:?}" "${ATTEMPT:?}"

# Bounds the loop. GitHub keeps a job queued for between minutes and hours before it gives up on it.
readonly MAX_ATTEMPTS=20

jobs=$(gh api --paginate "repos/$REPO/actions/runs/$RUN_ID/attempts/$ATTEMPT/jobs" --jq '.jobs[] | select(.conclusion == "failure" or .conclusion == "cancelled") | .id')
unplaced=0
other=0
for job in $jobs; do
  annotations=$(gh api "repos/$REPO/check-runs/$job/annotations" --jq '[.[] | select(.message | contains("was not acquired by Runner"))] | length')
  if [ "$annotations" -gt 0 ]; then
    unplaced=$((unplaced + 1))
  else
    other=$((other + 1))
  fi
done
if [ "$unplaced" -eq 0 ]; then
  echo "No job was left without a runner."
  exit 0
fi

if [ -n "${TAG:-}" ]; then
  if [ "${TRY:?}" -ge "$MAX_ATTEMPTS" ]; then
    echo "::error::The asset builds of $TAG still had unplaced jobs after $TRY runs."
    exit 1
  fi
  gh workflow run release-assets.yml --repo "$REPO" --ref "${REF:?}" -f tag="$TAG" -f try="$((TRY + 1))"
  echo "Started run $((TRY + 1)) of the asset builds of $TAG."
  exit 0
fi

if [ "$other" -gt 0 ]; then
  echo "$other jobs failed for another reason; leaving the run alone."
  exit 0
fi
# Re-running a superseded run would join its concurrency group and cancel or displace the newer one.
read -r workflow branch < <(gh api "repos/$REPO/actions/runs/$RUN_ID" --jq '"\(.workflow_id) \(.head_branch)"')
latest=$(gh api -X GET "repos/$REPO/actions/workflows/$workflow/runs" -f branch="$branch" -F per_page=1 --jq '.workflow_runs[0].id')
if [ "$latest" != "$RUN_ID" ]; then
  echo "A newer run exists for $branch; leaving this one alone."
  exit 0
fi
if [ "$ATTEMPT" -ge "$MAX_ATTEMPTS" ]; then
  echo "::error::Run $RUN_ID still had unplaced jobs after $ATTEMPT attempts."
  exit 1
fi
gh api -X POST "repos/$REPO/actions/runs/$RUN_ID/rerun-failed-jobs"
echo "Re-ran the unplaced jobs of run $RUN_ID (attempt $ATTEMPT)."
