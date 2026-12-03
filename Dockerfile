ARG AGENT_VERSION=5.282.0
ARG AWS_SSM_VERSION=v0.3.2

# Download and verify the Azure Pipelines agent and the Secrets Manager client.
FROM ubuntu:24.04 AS downloader
ARG AGENT_VERSION
ARG AWS_SSM_VERSION

RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# The checksums come from the corresponding upstream releases.
RUN set -eu; \
    arch=$(dpkg --print-architecture); \
    case "$arch" in \
        amd64) \
            agent_arch=x64; aws_ssm_arch=amd64; \
            agent_sha=d7a8f9cc0241dbd2d1b26b7ee225ca518fd07e62176aa04668ef1a90a9e41188; \
            aws_ssm_sha=a9ec9fc6471d1544af4577572ad8468e01b4586fa15726df57ef035714803506 ;; \
        arm64) \
            agent_arch=arm64; aws_ssm_arch=arm64; \
            agent_sha=aafb00197384cfb9923e8c969205991d3a5b88d84b3be39257ebe8e5e89b47a8; \
            aws_ssm_sha=fe8291597c436f2099d0293aa0d87bea4a021b2955f7ccea5722c63295e1465b ;; \
        armhf) \
            agent_arch=arm; aws_ssm_arch=arm; \
            agent_sha=c09002f5444a27cf693f851db893e7ccbc32ce5738dc853eb186c42627be17c1; \
            aws_ssm_sha=c7677bb3d1d1ba0c79c746299a8d2ca1010574e0bc38a0249a636a014c1d8e29 ;; \
        *) echo "Unsupported architecture: $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 "https://download.agent.dev.azure.com/agent/$AGENT_VERSION/vsts-agent-linux-$agent_arch-$AGENT_VERSION.tar.gz" -o /tmp/agent.tar.gz; \
    printf '%s  %s\n' "$agent_sha" /tmp/agent.tar.gz | sha256sum -c -; \
    mkdir -p /opt/dl; \
    tar -xzf /tmp/agent.tar.gz -C /opt/dl; \
    rm /tmp/agent.tar.gz; \
    curl -fsSL --retry 3 "https://github.com/hypolas/aws-ssm-lite/releases/download/$AWS_SSM_VERSION/aws-ssm-linux-$aws_ssm_arch" -o /usr/local/bin/aws-ssm; \
    printf '%s  %s\n' "$aws_ssm_sha" /usr/local/bin/aws-ssm | sha256sum -c -; \
    chmod +x /usr/local/bin/aws-ssm

# Install the Docker CLI and Compose plugin.
FROM ubuntu:24.04 AS docker-downloader

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    ca-certificates \
    gnupg \
    lsb-release \
    && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /usr/share/keyrings/docker-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker-archive-keyring.gpg] https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" | tee /etc/apt/sources.list.d/docker.list > /dev/null \
    && apt-get update \
    && apt-get install -y --no-install-recommends docker-ce-cli docker-compose-plugin \
    && rm -rf /var/lib/apt/lists/*

# Final stage: Minimal runtime image
FROM ubuntu:24.04
ARG AGENT_VERSION

# Avoid interactive prompts during installation
ENV DEBIAN_FRONTEND=noninteractive
# Install only necessary runtime dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    sudo \
    jq \
    git \
    procps \
    # .NET runtime dependencies for Azure DevOps agent
    libicu74 \
    liblttng-ust1t64 \
    libssl3t64 \
    && rm -rf /var/lib/apt/lists/*

# Copy binaries from build stages
COPY --from=downloader /opt/dl /opt/dl
COPY --from=downloader /usr/local/bin/aws-ssm /usr/local/bin/aws-ssm
COPY --from=docker-downloader /usr/bin/docker /usr/bin/docker
COPY --from=docker-downloader /usr/libexec/docker/cli-plugins/docker-compose /usr/libexec/docker/cli-plugins/docker-compose

# Create azureagent user
RUN useradd -m -s /bin/bash azureagent \
    && usermod -aG sudo azureagent \
    && echo "azureagent ALL=(ALL) NOPASSWD:ALL" >> /etc/sudoers

# Create necessary directories and adjust permissions
RUN mkdir -p /opt/setup-scripts \
    && mkdir -p /cache \
    && mkdir -p /data \
    && mkdir -p /usr/libexec/docker/cli-plugins \
    && chown -R azureagent:azureagent /opt/dl \
    && chown -R azureagent:azureagent /opt/setup-scripts \
    && chmod +x /usr/local/bin/aws-ssm \
    && chmod +x /usr/bin/docker \
    && chmod +x /usr/libexec/docker/cli-plugins/docker-compose

WORKDIR /opt/azagent

# Copy configuration scripts
COPY scripts/ /opt/setup-scripts/
RUN chmod +x /opt/setup-scripts/*.sh \
    && chown -R azureagent:azureagent /opt/setup-scripts

# Default environment variables
ENV INSTALL_FOLDER="/opt/azagent"
ENV AZP_URL=""
ENV AZP_TOKEN=""
ENV AZP_POOL=""
ENV AZP_AGENT_NAME=""
ENV AGENT_NUMBER=""
ENV INSTANCE_ID=""
ENV AWS_REGION=""
ENV AZURE_DEVOPS_TOKEN_SECRET_ARN=""
ENV DEFAULT_CONTAINER_IMAGE="ubuntu:24.04"
ENV DEFAULT_VOLUMES="/var/run/docker.sock:/var/run/docker.sock,/cache:/cache,/data:/data"

# Entrypoint script
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh \
    && chown -R azureagent:azureagent /opt/azagent

# Metadata labels
LABEL maintainer="Nicolas HYPOLITE" \
      description="Azure DevOps Agent with AWS Secrets Manager integration" \
      agent.version="$AGENT_VERSION" \
      org.opencontainers.image.source="https://github.com/hypolas/azure-devops-agent"

USER azureagent

ENTRYPOINT ["/entrypoint.sh"]
