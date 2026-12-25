#!/usr/bin/env bash
# Re-runs the failed jobs of attempt $ATTEMPT of run $RUN_ID of $REPO, a run of the workflow named $WORKFLOW, when no runner took some of them.
#
# A CI run is run again only when nothing else failed in it, since it could not pass, and only while it is the newest of its branch.
# A run that builds the assets of a release is run again even if other jobs failed too, however old it is: the release stays unpublished until the run is complete, and the run's concurrency group is its own.
set -euo pipefail
: "${REPO:?}" "${RUN_ID:?}" "${ATTEMPT:?}" "${WORKFLOW:?}"

# Bounds the loop. GitHub keeps a job queued for between minutes and hours before it gives up on it.
readonly MAX_ATTEMPTS=20

jobs=$(gh api --paginate "repos/$REPO/actions/runs/$RUN_ID/attempts/$ATTEMPT/jobs" --jq '.jobs[] | select(.conclusion == "failure" or .conclusion == "cancelled") | .id')
unplaced=0
other=0
for job in $jobs; do
  if [ "$(gh api "repos/$REPO/check-runs/$job/annotations" --jq '[.[] | select(.message | contains("was not acquired by Runner"))] | length')" -gt 0 ]; then
    unplaced=$((unplaced + 1))
  else
    other=$((other + 1))
  fi
done
if [ "$unplaced" -eq 0 ]; then
  echo "No job was left without a runner."
  exit 0
fi

if [ "$WORKFLOW" != "Release assets" ]; then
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
fi

if [ "$ATTEMPT" -ge "$MAX_ATTEMPTS" ]; then
  echo "::error::Run $RUN_ID still had unplaced jobs after $ATTEMPT attempts."
  exit 1
fi
gh api -X POST "repos/$REPO/actions/runs/$RUN_ID/rerun-failed-jobs"
echo "Re-ran the unplaced jobs of run $RUN_ID (attempt $ATTEMPT)."
