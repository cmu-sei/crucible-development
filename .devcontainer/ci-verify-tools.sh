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

if [ "$fail" -ne 0 ]; then
  echo
  echo "One or more tool checks failed."
  exit 1
fi

# The tool checks above stay offline and never contact a server. These exercise
# the docker-in-docker daemon: dockerd answers, a container runs, and a published
# port reaches it (containerd and the iptables backend the feature picks at
# container start). The image is on MCR, which has no anonymous pull rate limit,
# and is multi-arch.
echo
echo "Verifying the Docker daemon..."
daemon_ready=0
for _ in $(seq 1 30); do
  if docker info >/dev/null 2>&1; then
    daemon_ready=1
    break
  fi
  sleep 1
done
if [ "$daemon_ready" -ne 1 ]; then
  echo "  FAIL  dockerd      (docker info did not succeed within 30s)"
  docker info 2>&1 | tail -n 5 || true
  exit 1
fi
printf '  ok    %-12s %s\n' dockerd "$(docker info --format '{{.ServerVersion}} {{.Driver}} cgroup v{{.CgroupVersion}}')"

probe_image=mcr.microsoft.com/azurelinux/busybox:1.36
probe_name=ci-verify-docker-probe
probe_port=18080
docker rm -f "$probe_name" >/dev/null 2>&1 || true
if ! docker run -d --rm --name "$probe_name" -p "127.0.0.1:${probe_port}:8080" "$probe_image" \
  sh -c 'mkdir -p /w && echo ok > /w/index.html && exec httpd -f -p 8080 -h /w' >/dev/null; then
  echo "  FAIL  container    (docker run $probe_image)"
  exit 1
fi
port_ok=0
for _ in $(seq 1 15); do
  if [ "$(curl -fsS "http://127.0.0.1:${probe_port}/" 2>/dev/null)" = "ok" ]; then
    port_ok=1
    break
  fi
  sleep 1
done
docker rm -f "$probe_name" >/dev/null 2>&1 || true
if [ "$port_ok" -ne 1 ]; then
  echo "  FAIL  published-port (no response on 127.0.0.1:${probe_port} within 15s)"
  exit 1
fi
printf '  ok    %-12s %s\n' container "ran $probe_image, published port answered"

echo
echo "All tool and daemon checks passed."
