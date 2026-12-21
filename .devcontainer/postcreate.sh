#!/bin/bash
# Copyright 2025 Carnegie Mellon University. All Rights Reserved.
# Released under a MIT (SEI)-style license. See LICENSE.md in the project root for license information.

# Show git dirty status in zsh prompt
git config devcontainers-theme.show-dirty 1

mkdir -p /mnt/data/terraform/root /mnt/data/terraform/plugin-cache /mnt/data/terraform/plugins
sudo chown -R $(whoami): /home/vscode/.microsoft
sudo chown -R $(whoami): /mnt/data/
sudo chown -R $(whoami): /home/vscode/.nuget
sudo chown -R $(whoami): /home/vscode/.npm
sudo chown -R $(whoami): /home/vscode/.config/gh
sudo chown -R $(whoami): /home/vscode/.config/.jira && chmod 700 /home/vscode/.config/.jira
sudo chown -R $(whoami): /home/vscode/.ssh && chmod 700 /home/vscode/.ssh
mkdir -p /home/vscode/.cache/composer
sudo chown -R $(whoami): /home/vscode/.config/composer /home/vscode/.cache/composer

# The shell-history feature writes .zsh_history; before it, the Dockerfile wrote zsh_history to
# this same volume. Fold the old file in once, ahead of anything already written to the new one.
HIST_DIR=/home/vscode/.data/shell-history
if [ -f "${HIST_DIR}/zsh_history" ]; then
  cat "${HIST_DIR}/zsh_history" "${HIST_DIR}/.zsh_history" 2>/dev/null > "${HIST_DIR}/.zsh_history.tmp" \
    && mv -f "${HIST_DIR}/.zsh_history.tmp" "${HIST_DIR}/.zsh_history" \
    && rm -f "${HIST_DIR}/zsh_history"
fi

scripts/clone-repos.sh
scripts/add-moodle-mounts.sh
scripts/generate-xdebug-filter.sh

echo "Installing tools..."

# Install the gh-stack CLI extension and configure git for non-interactive use,
# per https://docs.github.com/en/pull-requests/get-started/stacked-prs-quickstart
# (the gh-stack Claude/Codex skill itself is listed in skills-lock.json and
# installed on container start by scripts/restore-skills.sh)
(gh extension install github/gh-stack) &
GH_STACK_PID=$!

(dotnet tool install --global dotnet-ef --version 10) &
DOTNET_EF_PID=$!

(npm config -g set fund false && npm install -g @angular/cli@latest) &
ANGULAR_PID=$!

# Moodle coding standard for PHP_CodeSniffer, used by scripts/moodle-lint.sh.
# Note the vendor is moodlehq, not moodle: moodle/moodle-cs does not exist on packagist.
# The composer plugin registers installed_paths on install, so `--standard=moodle` resolves
# with no further configuration.
(
  composer global config --no-plugins allow-plugins.dealerdirect/phpcodesniffer-composer-installer true
  composer global require moodlehq/moodle-cs
) &
MOODLE_CS_PID=$!

# Install Playwright test dependencies in the dev container
PLAYWRIGHT_TESTING_DIR="/mnt/data/crucible/crucible-tests"
if [ -d "$PLAYWRIGHT_TESTING_DIR" ]; then
  (
    cd "$PLAYWRIGHT_TESTING_DIR" || exit 1

    echo "Installing Playwright dependencies..."
    npm install

    # Browser binaries install into ~/.cache/ms-playwright, which is a named
    # volume so these persist across rebuilds.
    echo "Installing Playwright browser binaries..."
    npx playwright install chromium
    npx playwright install firefox
    # WebKit (the engine behind Safari) also needs system libraries from apt, which are not
    # in a persisted volume, so --with-deps reinstalls them on every rebuild.
    npx playwright install --with-deps webkit || echo "Warning: the WebKit install failed, so the webkit browser project will not run. Retry from $PLAYWRIGHT_TESTING_DIR with: npx playwright install --with-deps webkit" >&2
  ) &
  PLAYWRIGHT_SETUP_PID=$!
fi

wait $DOTNET_EF_PID $ANGULAR_PID ${PLAYWRIGHT_SETUP_PID:-} $GH_STACK_PID $MOODLE_CS_PID
echo "Tool installs complete."

# moodle-cs puts phpcs and phpcbf in the composer global bin dir, which is on no PATH. Symlink
# instead of setting PATH in devcontainer.json: containerEnv resolves ${containerEnv:PATH}
# literally and kills startup, and remoteEnv replaces the PATH userEnvProbe reads from the login
# shell, losing the aspire, claude and codex bin dirs.
COMPOSER_BIN="/home/vscode/.config/composer/vendor/bin"
for phptool in phpcs phpcbf; do
  if [ -x "${COMPOSER_BIN}/${phptool}" ]; then
    sudo ln -sf "${COMPOSER_BIN}/${phptool}" "/usr/local/bin/${phptool}"
  else
    echo "Warning: ${COMPOSER_BIN}/${phptool} missing, moodle-cs install may have failed" >&2
  fi
done

# Generate dotnet dev-cert. Needed if not using aspire extension launch profiles
dotnet dev-certs https --trust

# Generate crucible-dev certificates
CERT_DIR=".devcontainer/dev-certs"
CERT_FILE="${CERT_DIR}/crucible-dev.crt"
KEY_FILE="${CERT_DIR}/crucible-dev.key"

echo "Generating crucible-dev certificates..."
mkdir -p "${CERT_DIR}"

# Remove any existing files
if [ -e "${CERT_FILE}" ]; then
  echo "Overwriting existing certificate at ${CERT_FILE}..."
  rm -rf "${CERT_FILE}"
fi

if [ -e "${KEY_FILE}" ]; then
  echo "Overwriting existing key at ${KEY_FILE}..."
  rm -rf "${KEY_FILE}"
fi

# Generate self-signed certificate (valid for 365 days)
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "${KEY_FILE}" \
  -out "${CERT_FILE}" \
  -days 365 \
  -subj "/CN=localhost" \
  -addext "subjectAltName=DNS:localhost,DNS:crucible,DNS:keycloak,DNS:host.docker.internal,DNS:host.minikube.internal,DNS:host.containers.internal,DNS:*.dev.localhost,DNS:*.dev.internal,IP:127.0.0.1,IP:::1" \

# Set appropriate permissions
chmod 644 "${CERT_FILE}"
chmod 600 "${KEY_FILE}"

# Trust the generated certificate
sudo cp "${CERT_FILE}" /usr/local/share/ca-certificates/custom/crucible-dev.crt
sudo update-ca-certificates

# The playwright feature imports these into Chromium's NSS trust store at post-start, after
# this script has added crucible-dev.crt.
CUSTOM_CERT_SOURCE="/usr/local/share/ca-certificates/custom"

echo "Crucible-dev certificates generated and trusted."

# Stage custom CA certs so Minikube trusts them
MINIKUBE_CERT_DEST="${HOME}/.minikube/files/etc/ssl/certs/custom"
MOODLE_CERT_DEST="Crucible.AppHost/resources/moodle/certs"
MISP_CERT_DEST="Crucible.AppHost/resources/misp/certs"
if compgen -G "${CUSTOM_CERT_SOURCE}"'/*.crt' > /dev/null; then
  mkdir -p "${MINIKUBE_CERT_DEST}"
  cp "${CUSTOM_CERT_SOURCE}"/*.crt "${MINIKUBE_CERT_DEST}/"
  echo "Copied custom CA certificates to ${MINIKUBE_CERT_DEST}"
  mkdir -p "${MOODLE_CERT_DEST}"
  cp "${CUSTOM_CERT_SOURCE}"/*.crt "${MOODLE_CERT_DEST}/"
  echo "Copied custom CA certificates to ${MOODLE_CERT_DEST}"
  mkdir -p "${MISP_CERT_DEST}"
  cp "${CUSTOM_CERT_SOURCE}"/*.crt "${MISP_CERT_DEST}/"
  echo "Copied custom CA certificates to ${MISP_CERT_DEST}"
else
  echo "No custom CA certificates found in ${CUSTOM_CERT_SOURCE}; skipping copy."
fi

# Add helm repos
declare -A HELM_REPOS=(
  [cmusei]="https://cmu-sei.github.io/helm-charts"
  [prometheus-community]="https://prometheus-community.github.io/helm-charts"
  [ingress-nginx]="https://kubernetes.github.io/ingress-nginx"
  [kvaps]="https://kvaps.github.io/charts"
  [runix]="https://helm.runix.net"
  [grafana]="https://grafana.github.io/helm-charts"
)

for name in "${!HELM_REPOS[@]}"; do
  url="${HELM_REPOS[$name]}"
  helm repo add "$name" "$url"
done
