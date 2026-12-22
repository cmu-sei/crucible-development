#!/usr/bin/env bash
# Copyright 2026 Carnegie Mellon University. All Rights Reserved.
# Released under a MIT (SEI)-style license. See LICENSE.md in the project root for license information.
#
# Runs inside the built devcontainer via devcontainers/ci. Asserts each core
# tool is on PATH and can report its version, then that the Docker daemon runs
# containers. Exits non-zero if any tool is missing or broken, or the daemon check fails.

set -euo pipefail

fail=0

check() {
  local name="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    printf '  ok    %-12s %s\n' "$name" "$("$@" 2>&1 | head -n1)"
  else
    printf '  FAIL  %-12s (command: %s)\n' "$name" "$*"
    fail=1
  fi
}

echo "Verifying core tools..."
check dotnet     dotnet --version
check dotnet-10  bash -c 'dotnet --list-sdks | grep "^10\."'
check dotnet-11  bash -c 'dotnet --list-sdks | grep "^11\."'
check no-dotnet-8 bash -c '! dotnet --list-sdks | grep -q "^8\."'
check aspire     aspire --version
check node       node --version
check npm        npm --version
check gh         gh --version
check gh-stack   gh stack --version
check kubectl    kubectl version --client=true
check helm       helm version --short
check minikube   minikube version --short
check kubefwd    kubefwd version
check docker     docker --version
check terraform  terraform version
check go         go version
check task       task --version
check jira       jira version
check aws        aws --version
check ssm-plugin session-manager-plugin --version
check vale       vale --version
check playwright playwright-cli --version
# The playwright feature skips its desktop on WSL, which displays headed browsers through WSLg.
if ! grep -qi microsoft /proc/version 2>/dev/null; then
  check pw-desktop playwright-desktop status
fi
check claude     claude --version
check codex      codex --version
check omp        omp --version
check herdr      herdr --version
check dotnet-ef  dotnet ef --version
check ng         ng --version
check phpcs      phpcs --version
check phpcbf     phpcbf --version
check pyyaml     python3 -c 'import yaml; print(yaml.__version__)'

echo "Checking Angular MCP workspace discovery and guide selection..."
if ! timeout 20s python3 "$(dirname "$0")/ci-check-angular-mcp.py"; then
  echo "  FAIL  Angular MCP"
  fail=1
fi

# The tool checks above stay offline and never contact a server. These exercise
# the docker-in-docker daemon: dockerd answers, a container runs, and a published
# port reaches it (containerd and the iptables backend the feature picks at
# container start). The probe publishes on this container's own IPv4 address,
# not 127.0.0.1, because Docker's nat OUTPUT rule skips 127.0.0.0/8. docker-proxy
# also listens on that address and answers if DNAT doesn't apply, so the check
# also requires httpd to log this address as the client: DNAT keeps the source,
# docker-proxy connects from the bridge gateway. These checks run even when a
# tool check failed, so one CI run reports both. The image is on MCR, which has
# no anonymous pull rate limit, and is multi-arch. Every Docker and curl call is
# bounded, so a hung daemon or dropped traffic fails the check instead of
# stalling the job.
echo
echo "Verifying the Docker daemon..."
probe_diagnostics() {
  timeout 5 docker inspect -f 'container state: {{.State.Status}} exit={{.State.ExitCode}}' "$probe" 2>&1 || true
  timeout 5 docker logs "$probe" 2>&1 | tail -n 20 || true
}
docker_check() {
  local deadline=$((SECONDS + 30))
  until timeout 5 docker info >/dev/null 2>&1; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "  FAIL  dockerd      (docker info did not succeed within 30s)"
      timeout 5 docker info 2>&1 | tail -n 5 || true
      return 1
    fi
    sleep 1
  done
  printf '  ok    %-12s %s\n' dockerd \
    "$(timeout 5 docker info --format '{{.ServerVersion}} {{.Driver}} cgroup v{{.CgroupVersion}}')"

  local image=mcr.microsoft.com/azurelinux/busybox:1.36 addr port
  addr=$(hostname -I | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit } }')
  if [ -z "$addr" ]; then
    echo "  FAIL  published-port (no IPv4 address from hostname -I)"
    return 1
  fi
  # Unique name and a Docker-assigned host port, so the probe can't collide with
  # a developer's containers or another run of this script.
  probe="ci-verify-docker-probe-$$"
  trap 'timeout 15 docker rm -f "$probe" >/dev/null 2>&1 \
    || echo "  warn  could not remove probe container $probe" >&2' EXIT
  if ! timeout 180 docker run -d --name "$probe" -p "${addr}::8080" "$image" \
    sh -c 'mkdir -p /w && echo ok > /w/index.html && exec httpd -f -vv -p 8080 -h /w' >/dev/null; then
    echo "  FAIL  container    (docker run $image)"
    return 1
  fi
  if ! port=$(timeout 5 docker port "$probe" 8080/tcp | head -n1 | sed 's/.*://') \
    || ! [[ $port =~ ^[0-9]+$ ]]; then
    echo "  FAIL  published-port (docker port gave no host port: '${port:-}')"
    probe_diagnostics
    return 1
  fi
  deadline=$((SECONDS + 15))
  until [ "$(curl -fsS --noproxy '*' --connect-timeout 2 --max-time 3 "http://${addr}:${port}/" 2>/dev/null)" = "ok" ]; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "  FAIL  published-port (no response on ${addr}:${port} within 15s)"
      probe_diagnostics
      return 1
    fi
    sleep 1
  done
  # busybox httpd -vv logs the client as "[::ffff:<ipv4>]:<port>: url:/". dockerd
  # copies container output to its log asynchronously, so poll briefly.
  local log client_re="(^|[[:space:]:[])${addr//./\\.}]?:[0-9]+: url:"
  deadline=$((SECONDS + 5))
  until log=$(timeout 5 docker logs "$probe" 2>&1) && grep -qE "$client_re" <<<"$log"; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "  FAIL  iptables-dnat (port answered through docker-proxy, not iptables DNAT)"
      probe_diagnostics
      return 1
    fi
    sleep 1
  done
  printf '  ok    %-12s %s\n' container "ran $image, published port answered on ${addr} via DNAT"
}
docker_check || fail=1

echo
if [ "$fail" -ne 0 ]; then
  echo "One or more checks failed."
  exit 1
fi
echo "All tool and daemon checks passed."
