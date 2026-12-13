# The toolbox: every CLI this repo needs, pinned, in one image. Docker is the only thing your machine
# needs. Built and started by scripts/toolbox.sh; you don't run `docker build` yourself.
#
# Works on Apple Silicon (arm64) and Intel (amd64): BuildKit sets TARGETARCH to your machine's
# architecture and every download below picks the matching binary. (The APP images are a
# separate thing: Jib always builds those for amd64, the EKS nodes' architecture.)
FROM eclipse-temurin:21-jdk-noble

ARG TARGETARCH
ARG TERRAFORM_VERSION=1.17.2
ARG KUBECTL_VERSION=v1.36.6
ARG HELM_VERSION=v3.22.1
ARG AWSCLI_VERSION=2.40.3

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl unzip git make jq maven python3 python3-venv less groff bash-completion \
      gettext-base openssl postgresql-client xz-utils procps \
 && rm -rf /var/lib/apt/lists/*

# AWS CLI v2 (its zip names architectures x86_64 / aarch64)
RUN arch=$([ "$TARGETARCH" = "arm64" ] && echo aarch64 || echo x86_64) \
 && curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${arch}-${AWSCLI_VERSION}.zip" -o /tmp/awscli.zip \
 && unzip -q /tmp/awscli.zip -d /tmp \
 && /tmp/aws/install \
 && rm -rf /tmp/aws /tmp/awscli.zip

RUN curl -fsSL "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_${TARGETARCH}.zip" -o /tmp/tf.zip \
 && unzip -q /tmp/tf.zip terraform -d /usr/local/bin \
 && rm /tmp/tf.zip

RUN curl -fsSL "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${TARGETARCH}/kubectl" -o /usr/local/bin/kubectl \
 && chmod +x /usr/local/bin/kubectl

RUN curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-${TARGETARCH}.tar.gz" | tar xz -C /tmp \
 && mv "/tmp/linux-${TARGETARCH}/helm" /usr/local/bin/helm \
 && rm -rf "/tmp/linux-${TARGETARCH}"

# Node.js LTS for building the Angular UI (Angular 22 needs Node >= 22.22 or >= 24.13).
ARG NODE_VERSION=24.24.0
RUN arch=$([ "$TARGETARCH" = "arm64" ] && echo arm64 || echo x64) \
 && curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${arch}.tar.xz" \
    | tar xJ -C /usr/local --strip-components=1 --exclude='*.md' --exclude=LICENSE

# Python with 'cryptography' for scripts/render-kong.py (JWKS -> PEM).
RUN python3 -m venv /opt/py && /opt/py/bin/pip install --no-cache-dir "cryptography==51.0.1"
ENV PATH=/opt/py/bin:$PATH

# The repo is mounted at /work from your Mac. Files there may look owned by another user;
# without this, git refuses to read the repo and the image tag (git SHA) can't be computed.
RUN git config --system --add safe.directory /work \
 && printf '%s\n' \
      'source /usr/share/bash-completion/bash_completion' \
      'source <(kubectl completion bash); alias k=kubectl; complete -o default -F __start_kubectl k' \
      'PS1="(toolbox) \w \$ "' >> /root/.bashrc

WORKDIR /work
CMD ["bash"]
