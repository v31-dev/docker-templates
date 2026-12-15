FROM ubuntu:26.04

ENV DEBIAN_FRONTEND=noninteractive
ARG RUNNER_VERSION="2.339.0"

# Install packages
RUN apt-get update && \
    apt-get install -y -qq --no-install-recommends \
      curl wget jq git tini util-linux build-essential libssl-dev libffi-dev \
      python3 python3-venv python3-dev python3-pip \
      unzip iptables iputils-ping dnsutils rsync yq \
      nodejs npm ca-certificates gnupg lsb-release \
    && rm -rf /var/lib/apt/lists/*

# Install Go
ARG GO_VERSION="1.27.5"
ENV PATH="/usr/local/go/bin:$PATH"
RUN wget -nv https://go.dev/dl/go${GO_VERSION}.linux-amd64.tar.gz -O go.tar.gz \
  && tar -xzf go.tar.gz -C /usr/local \
  && rm -f go.tar.gz \
  && go version

# GitHub CLI
RUN mkdir -p -m 755 /etc/apt/keyrings \
    && out=$(mktemp) && wget -nv -O$out https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    && cat $out | tee /etc/apt/keyrings/githubcli-archive-keyring.gpg > /dev/null \
    && chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && rm -f "$out" \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | tee /etc/apt/sources.list.d/github-cli.list > /dev/null \
    && apt-get update \
    && apt-get install -y -qq gh \
    && rm -rf /var/lib/apt/lists/*

# Install the runner
RUN mkdir /actions-runner && cd /actions-runner && \
    curl -fsSL -o actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz \
      https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz && \
    tar xzf ./actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz && \
    rm -f actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz

# Install runner dependencies
RUN apt-get update && \
    apt-get install -y -qq --no-install-recommends libssl3t64 libicu78 && \
    /actions-runner/bin/installdependencies.sh && \
    rm -rf /var/lib/apt/lists/*

# Jobs run as github; the entrypoint stays root so jobs can't read its token or outlive their job.
# The sticky runner root lets github write its JIT config files but not rename root's bin/ or externals/.
RUN useradd -m -s /bin/bash github && \
    chown -R root:root /actions-runner /home/github && \
    chmod 0555 /home/github && \
    chown root:github /actions-runner && \
    chmod 1775 /actions-runner && \
    install -d -o github -g github /actions-runner/_work /actions-runner/_diag

COPY --chmod=0755 entrypoint.sh /entrypoint.sh

# Runner binaries are read-only; update by bumping RUNNER_VERSION and rebuilding
ENV ACTIONS_RUNNER_DISABLE_UPDATE=true

WORKDIR /actions-runner

ENTRYPOINT ["/usr/bin/tini", "--", "/entrypoint.sh"]
