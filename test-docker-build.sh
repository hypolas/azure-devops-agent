#!/bin/bash
# Build the image locally or test an image already loaded by CI.
set -euo pipefail

image=${1:-azure-agent:test}
if [ "$#" -eq 0 ]; then
    docker buildx build --load --tag "$image" .
fi

expected_version=$(sed -n 's/^ARG AGENT_VERSION=//p' Dockerfile)
test -n "$expected_version"
test "$(docker image inspect --format '{{ index .Config.Labels "agent.version" }}' "$image")" = "$expected_version"

docker run --rm --network none --entrypoint aws-ssm "$image" --version
docker run --rm --network none --entrypoint docker "$image" compose version

# Substitute registration only. The real entrypoint starts the packaged
# listener in version mode, so this test needs no account or Docker socket.
stub_dir=$(mktemp -d)
trap 'rm -rf "$stub_dir"' EXIT
cat > "$stub_dir/configure-agent.sh" <<'EOF'
#!/bin/bash
set -eu
agent_dir="$1/$6"
mkdir -p "$agent_dir"
cat > "$agent_dir/run.sh" <<'RUN'
#!/bin/bash
exec /opt/dl/bin/Agent.Listener --version
RUN
chmod +x "$agent_dir/run.sh"
EOF
chmod 755 "$stub_dir" "$stub_dir/configure-agent.sh"

output=$(docker run --rm --network none \
    -e AZP_URL=https://dev.azure.com/test \
    -e AZP_TOKEN=test-token \
    -e AZP_POOL=test-pool \
    -e AZP_AGENT_NAME=test-agent \
    -e AGENT_NUMBER=1 \
    -e INSTANCE_ID=test \
    --mount "type=bind,source=$stub_dir/configure-agent.sh,target=/opt/setup-scripts/configure-agent.sh,readonly" \
    "$image")
printf '%s\n' "$output"
grep -Fxq "$expected_version" <<< "$output"
