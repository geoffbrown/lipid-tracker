#!/usr/bin/env bash
# Creates the AWS Amplify app for LipidLog or Grip Strength: the app, its
# environment variables, the main and staging branches, the first builds and
# the custom domain. See AWS-MIGRATION.md, phases 1 and 3.
#
#   scripts/amplify-setup.sh grip      example.com [region]
#   scripts/amplify-setup.sh lipidlog  example.com [region]
#
# Run it on your own computer, where you are already signed in:
#   aws  (AWS CLI v2: `aws sts get-caller-identity` must work)
#   gh   (`gh auth status` must show github.com)
#
# Safe to re-run: it stops if the Amplify app already exists, and skips the
# budget and the staging branch if they already exist. Works with macOS bash 3.2.
set -euo pipefail

APP_KEY="${1:-}"
DOMAIN="${2:-}"
export AWS_REGION="${3:-${AWS_REGION:-us-east-1}}"
OWNER="geoffbrown"

case "$APP_KEY" in
  grip)     REPO="grip-strength"; NAME="grip-strength"; SUB="grip" ;;
  lipidlog) REPO="lipid-tracker"; NAME="lipidlog";      SUB="lipidlog" ;;
  *) echo "usage: $0 grip|lipidlog <your-domain> [region]" >&2; exit 2 ;;
esac
[ -n "$DOMAIN" ] || { echo "usage: $0 $APP_KEY <your-domain> [region]" >&2; exit 2; }

step() { printf '\n== %s\n' "$*"; }
die()  { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

for tool in aws gh openssl; do
  command -v "$tool" >/dev/null || die "$tool is not installed"
done

step "Checking sign-ins"
ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)" \
  || die "aws is not signed in (try: aws sso login, or aws configure)"
echo "AWS account $ACCOUNT_ID, region $AWS_REGION"
gh auth status --hostname github.com >/dev/null 2>&1 || die "gh is not signed in (run: gh auth login)"

step "Checking $OWNER/$REPO has amplify.yml on main"
gh api "repos/$OWNER/$REPO/contents/amplify.yml?ref=main" --jq .name >/dev/null 2>&1 \
  || die "amplify.yml is not on main yet. Merge the Amplify pull request in $REPO first."

# --- Budget (once per account) ------------------------------------------------
step "Budget alarm"
if aws budgets describe-budget --account-id "$ACCOUNT_ID" --budget-name personal-apps >/dev/null 2>&1; then
  echo "Budget 'personal-apps' already exists."
else
  # shellcheck disable=SC2016  # literal dollar sign
  printf 'Email for the $5/month budget alert (blank to skip): '
  read -r ALERT_EMAIL
  if [ -n "$ALERT_EMAIL" ]; then
    aws budgets create-budget --account-id "$ACCOUNT_ID" \
      --budget '{"BudgetName":"personal-apps","BudgetLimit":{"Amount":"5","Unit":"USD"},"TimeUnit":"MONTHLY","BudgetType":"COST"}' \
      --notifications-with-subscribers "[{\"Notification\":{\"NotificationType\":\"ACTUAL\",\"ComparisonOperator\":\"GREATER_THAN\",\"Threshold\":80,\"ThresholdType\":\"PERCENTAGE\"},\"Subscribers\":[{\"SubscriptionType\":\"EMAIL\",\"Address\":\"$ALERT_EMAIL\"}]}]"
    echo "Budget created."
  else
    echo "Skipped."
  fi
fi

# --- Amplify app --------------------------------------------------------------
step "Amplify app '$NAME'"
EXISTING="$(aws amplify list-apps --query "apps[?name=='$NAME'].appId" --output text)"
[ -z "$EXISTING" ] || die "An Amplify app named $NAME already exists ($EXISTING). Delete it or finish it in the console."

GRIP_TOKEN=""
if [ "$APP_KEY" = "grip" ]; then
  GRIP_TOKEN="$(openssl rand -hex 32)"
  ENV_JSON="{\"GRIP_MCP_TOKEN\":\"$GRIP_TOKEN\"}"
else
  printf 'NEXT_PUBLIC_SUPABASE_URL [https://akevwzlymqpyrgtlqald.supabase.co]: '
  read -r SB_URL
  SB_URL="${SB_URL:-https://akevwzlymqpyrgtlqald.supabase.co}"
  printf 'NEXT_PUBLIC_SUPABASE_ANON_KEY (Supabase → Project Settings → API; input hidden): '
  read -rs SB_KEY; echo
  [ -n "$SB_KEY" ] || die "the anon key is required; without it the app builds in local-store mode"
  ENV_JSON="{\"NEXT_PUBLIC_SUPABASE_URL\":\"$SB_URL\",\"NEXT_PUBLIC_SUPABASE_ANON_KEY\":\"$SB_KEY\"}"
fi

# The GitHub token is passed straight to AWS to authorise the Amplify GitHub
# App on this repo. AWS does not store it, and it is never printed.
APP_ID="$(aws amplify create-app \
  --name "$NAME" \
  --repository "https://github.com/$OWNER/$REPO" \
  --access-token "$(gh auth token)" \
  --platform WEB_COMPUTE \
  --environment-variables "$ENV_JSON" \
  --query app.appId --output text)" || die "create-app failed. If it mentions GitHub access, install the Amplify GitHub App on $OWNER/$REPO (Amplify console → Create new app → GitHub does this) and re-run."
echo "Created app $APP_ID"

# --- Branches -----------------------------------------------------------------
step "staging branch on GitHub"
if gh api "repos/$OWNER/$REPO/git/ref/heads/staging" >/dev/null 2>&1; then
  echo "staging already exists."
else
  MAIN_SHA="$(gh api "repos/$OWNER/$REPO/git/ref/heads/main" --jq .object.sha)"
  gh api "repos/$OWNER/$REPO/git/refs" -f ref=refs/heads/staging -f sha="$MAIN_SHA" >/dev/null
  echo "Created staging from main ($MAIN_SHA)."
fi

step "Amplify branches"
aws amplify create-branch --app-id "$APP_ID" --branch-name main \
  --stage PRODUCTION --framework "Next.js - SSR" --enable-auto-build >/dev/null
aws amplify create-branch --app-id "$APP_ID" --branch-name staging \
  --stage DEVELOPMENT --framework "Next.js - SSR" --enable-auto-build >/dev/null
aws amplify start-job --app-id "$APP_ID" --branch-name main    --job-type RELEASE >/dev/null
aws amplify start-job --app-id "$APP_ID" --branch-name staging --job-type RELEASE >/dev/null
echo "Builds started for main and staging."

# --- Domain -------------------------------------------------------------------
step "Custom domain"
if aws amplify create-domain-association --app-id "$APP_ID" --domain-name "$DOMAIN" \
     --no-enable-auto-sub-domain \
     --sub-domain-settings "prefix=$SUB,branchName=main" "prefix=$SUB-staging,branchName=staging" >/dev/null; then
  echo "Requested $SUB.$DOMAIN and $SUB-staging.$DOMAIN. Certificate and DNS take 5-30 minutes."
else
  cat <<EOF
Could not attach $DOMAIN to this app. The usual cause is that another Amplify
app (the personal site) already owns the root domain. Add the subdomains in the
console instead: Amplify → $NAME → Hosting → Custom domains → Add domain, enter
$SUB.$DOMAIN, and choose manual DNS if it asks; then add the CNAMEs it shows to
the Route 53 hosted zone. Do not add them through the personal site's app.
EOF
fi

# --- Summary ------------------------------------------------------------------
step "Done"
cat <<EOF
App:      https://$AWS_REGION.console.aws.amazon.com/amplify/apps/$APP_ID
Test now: https://main.$APP_ID.amplifyapp.com     (run the AWS-MIGRATION.md Phase 4 checklist here)
Staging:  https://staging.$APP_ID.amplifyapp.com
Later:    https://$SUB.$DOMAIN   and   https://$SUB-staging.$DOMAIN

Do not change Supabase or Claude yet. That is Phase 5, after the checklist passes.
EOF
if [ -n "$GRIP_TOKEN" ]; then
  cat <<EOF

GRIP_MCP_TOKEN (save this in your password manager now; it is not shown again,
though it can be read back from the Amplify console's environment variables):

  $GRIP_TOKEN
EOF
fi
