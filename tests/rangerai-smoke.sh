#!/usr/bin/env bash
# Copyright 2026 Carnegie Mellon University. All Rights Reserved.
# Released under a MIT (SEI)-style license. See LICENSE.md in the project root for license information.

# Match the UI hosting mode and login settings of the running AppHost:
#   bash tests/rangerai-smoke.sh dev           # RangerAI
#   bash tests/rangerai-smoke.sh dev keycloak  # RangerAI + Keycloak
#   bash tests/rangerai-smoke.sh prod          # Launch:Prod includes RangerAI
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 || ! $1 =~ ^(dev|prod)$ || ($# == 2 && $2 != keycloak) ]]; then
  echo "Usage: bash tests/rangerai-smoke.sh dev|prod [keycloak]" >&2
  exit 2
fi
mode=$1

# Exercise client-side routes and the API through the browser-facing ports.
for route in http://localhost:4320/events/harbor-ttx http://localhost:4330/admin; do
  page=$(curl -fsS -H 'Accept: text/html' "$route")
  grep -q '<app-root' <<<"$page"
  if [[ $mode == dev ]]; then
    grep -q '/@vite/client' <<<"$page"
  elif grep -q '/@vite/client' <<<"$page"; then
    echo "Production route $route loaded the Vite development client" >&2
    exit 1
  fi
done

# GraySpace runs with every RangerAI profile, simulated. Its sign-in follows the profile: its own local
# accounts under RangerAI, the crucible realm under RangerAI + Keycloak.
if [[ ! -d /mnt/data/crucible/grayspace ]]; then
  echo "GraySpace isn't cloned, so the AppHost left it out. Run scripts/clone-repos.sh and restart the AppHost." >&2
  exit 1
fi
curl -fsS http://localhost:8010/health >/dev/null
status=$(curl -sS --output /dev/null --write-out '%{http_code}' http://localhost:3000/api/v1/deployments)
[[ $status == 401 ]] || { echo "GraySpace's deployments returned $status without a sign-in, expected 401" >&2; exit 1; }
# The app switchers and the dashboard's Swagger link use the ports the apps have here.
switcher='map({(.id): .url}) | add | .["mission-control"] == "http://localhost:4330" and
  .grayspace == "http://localhost:3000" and .chronicle == "http://localhost:4320"'
# A GraySpace checkout predating Keycloak sign-in (grayspace#18) keeps local accounts even under
# RangerAI + Keycloak, as the AppHost does, so key off the same control/oidc.py the AppHost checks.
if [[ ${2:-} == keycloak && -f /mnt/data/crucible/grayspace/grayspace-web/backend/control/oidc.py ]]; then
  # Local accounts are off: GraySpace offers only Keycloak, and its login redirects to the realm as grayspace.ui.
  curl -fsS http://localhost:3000/api/v1/auth/providers | jq -e '.providers == ["oidc"]' >/dev/null
  redirect=$(curl -fsS --output /dev/null --write-out '%{redirect_url}' 'http://localhost:3000/api/v1/auth/oidc/login')
  query="&${redirect#*\?}&"
  if [[ $redirect != https://localhost:8443/realms/crucible/protocol/openid-connect/auth\?* ||
        $query != *"&client_id=grayspace.ui&"* ]]; then
    echo "Expected GraySpace to redirect to Keycloak with client grayspace.ui, got $redirect" >&2
    exit 1
  fi
  # A realm access token for admin is accepted as a bearer token and maps to the admin role. This also
  # exercises the grayspace audience scope and GraySpace verifying the token with GRAYSPACE_OIDC_CA_BUNDLE.
  # --insecure: Keycloak serves the local development certificate.
  grayspace_token=$(curl -fsSk -X POST https://localhost:8443/realms/crucible/protocol/openid-connect/token \
    -d grant_type=password -d client_id=grayspace.ui -d username=admin -d password=admin -d scope=openid |
    jq -er '.access_token')
  me=$(curl -fsS -H "Authorization: Bearer $grayspace_token" http://localhost:3000/api/v1/me)
  jq -e '.user.role == "admin" and .user.source == "oidc"' <<<"$me" >/dev/null
  # Adoption (GRAYSPACE_OIDC_ADOPT_LOCAL): the Keycloak admin takes over the account that owns dev and dev2,
  # rather than getting a fresh, empty one.
  owner=$(curl -fsS -H "Authorization: Bearer $grayspace_token" http://localhost:3000/api/v1/deployments |
    jq -r '.[] | select(.id == "dev") | .owner')
  [[ $owner == "$(jq -r '.user.username' <<<"$me")" ]] ||
    { echo "Expected the Keycloak admin to own the dev deployment (adoption), but owner is '$owner'" >&2; exit 1; }
else
  # Sign in with a seeded local account through the UI's API proxy.
  grayspace_token=$(curl -fsS -X POST http://localhost:3000/api/v1/auth/login -H 'Content-Type: application/json' \
    -d '{"username":"admin","password":"grayspace-dev"}' | jq -er '.token')
fi
# List the simulated deployments and check the app switcher, with whichever sign-in the profile uses.
curl -fsS -H "Authorization: Bearer $grayspace_token" http://localhost:3000/api/v1/deployments |
  jq -e 'map(.id) | index("dev") != null' >/dev/null
curl -fsS -H "Authorization: Bearer $grayspace_token" http://localhost:3000/api/apps | jq -e "$switcher" >/dev/null
curl -fsS --output /dev/null http://localhost:8010/control/docs
# The targets are "unknown" until Prometheus's first scrape (every 5s).
for attempt in {1..12}; do
  if curl -fsS http://localhost:9090/api/v1/targets |
      jq -e '[.data.activeTargets[] | select(.labels.job == "frr" or .labels.job == "node") | .health] | sort == ["up", "up"]' >/dev/null; then
    break
  fi
  [[ $attempt -lt 12 ]] || { echo "Prometheus isn't scraping GraySpace's simulated router metrics" >&2; exit 1; }
  sleep 5
done
echo "GraySpace API health, sign-in, simulated deployments, app switcher and Prometheus scrape targets passed."

if [[ ${2:-} == keycloak ]]; then
  for path in localhost:4320/api/chronicles localhost:4330/api/me localhost:4330/api/admin/scenario-types; do
    status=$(curl -sS --output /dev/null --write-out '%{http_code}' "http://$path")
    [[ $status == 401 ]] || { echo "$path returned $status, expected 401" >&2; exit 1; }
  done

  check_login() {
    local port=$1 client=$2 redirect query
    redirect=$(curl -fsS --output /dev/null --write-out '%{redirect_url}' "http://localhost:$port/api/auth/login")
    query="&${redirect#*\?}&"
    if [[ $redirect != https://localhost:8443/realms/crucible/protocol/openid-connect/auth\?* ||
          $query != *"&client_id=$client&"* ]]; then
      echo "Expected the UI on $port to redirect to Keycloak with client $client" >&2
      exit 1
    fi
  }
  check_login 4320 chronicle.ui
  check_login 4330 mission-control.ui

  token_url=https://localhost:8443/realms/crucible/protocol/openid-connect/token
  user_token() {
    curl -kfsS -d grant_type=password -d client_id=mission-control.ui \
      -d username="$1" --data-urlencode password="$2" "$token_url" | jq -er .access_token
  }
  # The realm's Administrator role makes admin a Mission Control administrator.
  admin_token=$(user_token admin admin)
  curl -fsS -H "Authorization: Bearer $admin_token" http://localhost:4330/api/me |
    jq -e '.user == "admin" and .admin == true and .mode == "Keycloak"' >/dev/null
  curl -fsS -H "Authorization: Bearer $admin_token" http://localhost:4330/api/admin/scenario-types | jq -e 'type == "array"' >/dev/null

  # Mission Control's service account, as AppHost.cs configures it, can publish to Chronicle (the Integration role).
  service_token=$(curl -kfsS -d grant_type=client_credentials -d client_id=mission-control.service \
    -d client_secret=f1d58ac0e58a3ab290d22ecd064a54dd "$token_url" | jq -er .access_token)
  curl -fsS -H "Authorization: Bearer $service_token" http://localhost:4320/api/me |
    jq -e '.permissions | index("CreateRecords") and index("PublishEntries")' >/dev/null
  echo "RangerAI $mode UI routes, anonymous access checks, Keycloak login redirects, roles and service account passed."
  exit 0
fi

curl -fsS http://localhost:4320/api/chronicles | jq -e 'type == "array"' >/dev/null
curl -fsS http://localhost:4330/api/me | jq -e '.user == "dev" and .admin == true' >/dev/null
curl -fsS http://localhost:4330/api/admin/scenario-types | jq -e 'type == "array"' >/dev/null
curl -fsS http://localhost:4320/api/apps | jq -e "$switcher" >/dev/null
curl -fsS http://localhost:4330/api/apps | jq -e "$switcher" >/dev/null
echo "RangerAI $mode UI routes, API proxies, app switchers and default administrator passed."
