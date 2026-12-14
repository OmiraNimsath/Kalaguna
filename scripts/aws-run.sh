#!/usr/bin/env bash
# Runs a bash script on the Kalaguna AWS instance through Systems Manager,
# waits for it, and prints its output. No SSH: the instance's agent fetches
# the command from Systems Manager.
#
#   scripts/aws-run.sh [timeout-seconds] < script.sh
#   echo 'kubectl get pods -A' | scripts/aws-run.sh
#
# The script comes from stdin and runs as root, in bash, from /opt/kalaguna,
# with the cluster's kubeconfig. The timeout defaults to 3600 seconds.
#
# It finds the running instance tagged Project=kalaguna in AWS_REGION
# (default ap-south-1), and waits up to 10 minutes for its agent to come
# online, which takes a few minutes after a new instance boots.
#
# Exit codes: the script's own result (0 when it succeeded, 1 when it failed
# or timed out), or 3 when no Kalaguna instance is running.
#
# Needs the AWS CLI, signed in (aws login on a laptop, OIDC in GitHub
# Actions), and jq.
set -euo pipefail

timeout="${1:-3600}"
region="${AWS_REGION:-ap-south-1}"

case "$timeout" in
  ''|*[!0-9]*) echo "usage: $0 [timeout-seconds] < script.sh" >&2; exit 2 ;;
esac

instance="$(aws ec2 describe-instances --region "$region" \
  --filters Name=tag:Project,Values=kalaguna Name=instance-state-name,Values=running \
  --query 'Reservations[].Instances[].InstanceId' --output text)"
instance="${instance%%[[:space:]]*}"
if [ -z "$instance" ] || [ "$instance" = None ]; then
  echo "No running Kalaguna instance in $region." >&2
  exit 3
fi

ping=""
for _ in $(seq 1 60); do
  ping="$(aws ssm describe-instance-information --region "$region" \
    --filters "Key=InstanceIds,Values=$instance" \
    --query 'InstanceInformationList[0].PingStatus' --output text 2>/dev/null || true)"
  [ "$ping" = Online ] && break
  sleep 10
done
if [ "$ping" != Online ]; then
  echo "$instance has not connected to Systems Manager after 10 minutes." >&2
  exit 1
fi

script="$(cat)"

# AWS-RunShellScript runs its commands with sh. They write the script to a
# file and hand it to bash instead, so it can use bash, and set the
# environment a login shell on the instance would have.
params="$(jq -n --arg script "$script" --arg timeout "$timeout" \
  --arg open "cat > /tmp/kalaguna-run.sh <<'KALAGUNA_SCRIPT'" '{
    commands: [
      $open, $script, "KALAGUNA_SCRIPT",
      "export HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
      "cd /opt/kalaguna 2>/dev/null || cd /root",
      "bash /tmp/kalaguna-run.sh"
    ],
    executionTimeout: [$timeout]
  }')"

command_id="$(aws ssm send-command --region "$region" --instance-ids "$instance" \
  --document-name AWS-RunShellScript --comment "kalaguna scripts/aws-run.sh" \
  --parameters "$params" --query Command.CommandId --output text)"
echo "Running on $instance (command $command_id)" >&2

started=$SECONDS
deadline=$((SECONDS + timeout + 120))
last_note=0
status=Pending
while :; do
  sleep 10
  # Right after sending, the invocation may not exist yet; keep waiting.
  status="$(aws ssm get-command-invocation --region "$region" \
    --command-id "$command_id" --instance-id "$instance" \
    --query Status --output text 2>/dev/null || echo Pending)"
  case "$status" in
    Pending|InProgress|Delayed|Cancelling) ;;
    *) break ;;
  esac
  if [ "$SECONDS" -ge "$deadline" ]; then
    status=TimedOut
    break
  fi
  if [ $((SECONDS - last_note)) -ge 60 ]; then
    echo "  still running ($(( (SECONDS - started) / 60 )) min)" >&2
    last_note=$SECONDS
  fi
done

# Systems Manager keeps the first 24,000 characters of each stream.
aws ssm get-command-invocation --region "$region" \
  --command-id "$command_id" --instance-id "$instance" \
  --query StandardOutputContent --output text 2>/dev/null || true
errors="$(aws ssm get-command-invocation --region "$region" \
  --command-id "$command_id" --instance-id "$instance" \
  --query StandardErrorContent --output text 2>/dev/null || true)"
if [ -n "$errors" ] && [ "$errors" != None ]; then
  printf '%s\n' "$errors" >&2
fi

if [ "$status" != Success ]; then
  echo "The script ended with status $status." >&2
  exit 1
fi
