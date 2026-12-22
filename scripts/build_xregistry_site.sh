#!/bin/bash
# run on Linux
set -e

CONTAINER_NAME="xregistry-server"
ARCHIVE_PATH="/tmp/xr_live_data.tar.gz"

# Determine repository root directory
SCRIPT_DIR=$(dirname "$(readlink -f "$PWD/$0")")
REPO_ROOT=$(readlink -f "$SCRIPT_DIR/..")
if [ -n "$GITHUB_ACTIONS" ]; then
  REPO_ROOT="$GITHUB_WORKSPACE"
  echo "Running on GitHub Actions. Using GITHUB_WORKSPACE as repository root: $REPO_ROOT"
fi
DATA_EXPORT_DIR="$REPO_ROOT/src/api/registry"

echo "Script directory: $SCRIPT_DIR"
echo "Repository root directory: $REPO_ROOT"
echo "Data export directory: $DATA_EXPORT_DIR"
echo "Container name: $CONTAINER_NAME"
echo "Archive path: $ARCHIVE_PATH"

RUNNING_CONTAINER=$(docker ps -q -f name="${CONTAINER_NAME}")
if [ -n "$RUNNING_CONTAINER" ]; then
  echo "Container ${CONTAINER_NAME} is already running."
  exit 0
fi

# Serve the API at / instead of the UI for the /xr commands below.
CONTAINER_ID=$(docker run -d --name "${CONTAINER_NAME}" -v "$REPO_ROOT:/workspace" -p 8080:8080 \
  ghcr.io/xregistry/xrserver-mysql --recreatedb --rootapp=xreg)

cleanup() {
  echo "Stopping and removing xregistry server..."
  docker stop "${CONTAINER_ID}"
  docker rm "${CONTAINER_ID}"
}
trap cleanup EXIT

# Wait for the server to be ready
echo "Waiting for xregistry server to be ready..."
attempts=30
until status=$(curl --silent --max-time 5 --output /dev/null \
  --write-out '%{http_code}' http://localhost:8080) && [ "$status" = 200 ]; do
  attempts=$((attempts - 1))
  if [ "$attempts" -eq 0 ]; then
    echo "Timed out waiting for xregistry server to be ready." >&2
    exit 1
  fi
  sleep 5
done

# Update the model
echo "Updating model..."
echo "Downloading model.json..."
if ! curl -fsSL "https://raw.githubusercontent.com/xregistry/spec/refs/heads/main/schema/model.json" -o "$DATA_EXPORT_DIR/model.json"; then
  echo "Failed to download model.json" >&2
  exit 1
fi
if ! docker exec "${CONTAINER_ID}" /xr model update /workspace/src/api/registry/model.json -s localhost:8080; then
  echo "Failed to update model" >&2
  exit 1
fi

# Apply registry using registry.json
echo "Applying registry from /src/api/registry/registry.json..."
docker exec "${CONTAINER_ID}" /xr import -d @/workspace/src/api/registry/registry.json -s localhost:8080

# Export the live data as a tarball
echo "Exporting live data to $ARCHIVE_PATH..."
docker exec "${CONTAINER_ID}" /bin/sh -ec "
  mkdir -p /tmp/live
  /xr download --index index.json -s localhost:8080 /tmp/live -u https://json.schemastore.org/api/registry
  cd /tmp/live
  tar czf $ARCHIVE_PATH .
"

# Copy the archive to the host
echo "Copying archive to $DATA_EXPORT_DIR..."
mkdir -p "$DATA_EXPORT_DIR"
docker cp "${CONTAINER_ID}:$ARCHIVE_PATH" "$DATA_EXPORT_DIR/xr_live_data.tar.gz"
tar xzf "$DATA_EXPORT_DIR/xr_live_data.tar.gz" -C "$DATA_EXPORT_DIR"
rm "$DATA_EXPORT_DIR/xr_live_data.tar.gz"
