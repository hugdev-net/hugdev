# syntax=docker/dockerfile:1.7

# Build:
#   socat TCP-LISTEN:7898,bind=172.17.0.1,fork,reuseaddr TCP:127.0.0.1:7898
#   docker build --add-host=host.docker.internal=host-gateway --progress=plain -t hermes-agent-base .
#
#   如何使用：
#     - docker run --restart unless-stopped hermes_agent_base hermes gateway run  # 启动 hermes agent 服务
#     - docker run --rm -it hermes_agent_base hermes # 单次执行 hermes cli 命令
#     - docker run --rm -it --entrypoint /bin/bash hermes_agent_base # 强制进 shell


FROM ubuntu22_base:latest

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ARG DEBIAN_FRONTEND=noninteractive
ARG USER=agent
ARG GROUP=${USER}
ARG USER_ID=1263
ARG GROUP_ID=${USER_ID}
ARG HERMES_INSTALL_URL=https://hermes-agent.nousresearch.com/install.sh
ARG PROXY_URL=socks5://host.docker.internal:7898/

ENV DEBIAN_FRONTEND=noninteractive \
    HOME=/home/${USER} \
    TZ=Asia/Shanghai \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    HERMES_HOME=/home/${USER}/.hermes \
    HERMES_WRITE_SAFE_ROOT=/readonly \
    HERMES_DISABLE_LAZY_INSTALLS=1 \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    UV_DEFAULT_INDEX=https://mirrors.aliyun.com/pypi/simple/ \
    PATH=/home/${USER}/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

RUN set -eux; \
    apt-get update; \
    apt-get purge -y unattended-upgrades update-notifier-common ubuntu-release-upgrader-core motd-news-config || true; \
    apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      git \
      vim \
      strace \
      iproute2 \
      procps \
      lsof \
      htop \
      xz-utils \
      net-tools \
      iputils-ping \
      tini \
      ripgrep \
      ffmpeg \
      libatomic1 \
      libffi-dev \
      libssl-dev; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*

RUN set -eux; \
    groupadd --gid "${GROUP_ID}" ${USER}; \
    useradd --uid "${USER_ID}" --gid "${GROUP_ID}" --create-home --home-dir /home/${USER} --shell /bin/bash ${USER}; \
    install -d -o ${USER} -g ${GROUP} -m 0750 /home/${USER}/.hermes; \
    install -d -o ${USER} -g ${GROUP} -m 0755 /workspace; \
    install -d -o root -g root -m 0555 /readonly

# Install Hermes as the unprivileged user so the checkout, venv, and command
# link are created under the user's home directory.
USER ${USER}

# Install Hermes Agent with the specified proxy URL.
#RUN set -eux; \
#    cd /home/${USER}; \
#    export http_proxy="${PROXY_URL}"; \
#    export https_proxy="${PROXY_URL}"; \
#    git config --global http.proxy "${PROXY_URL}"; \
#    git config --global https.proxy "${PROXY_URL}"; \
#    mkdir -p "${HERMES_HOME}"; \
#    touch "${HERMES_HOME}/.no-bundled-skills"; \
#    curl -fsSL "${HERMES_INSTALL_URL}" | bash -s -- --skip-browser --skip-setup --skip-computer-use --non-interactive

RUN set -eux; \
    cd /home/${USER}; \
    mkdir -p "${HERMES_HOME}"; \
    touch "${HERMES_HOME}/.no-bundled-skills"; \
    curl -fsSL "${HERMES_INSTALL_URL}" | bash -s -- --skip-browser --skip-setup --skip-computer-use --non-interactive

USER root

RUN set -eux; \
    chown -R root:root /home/${USER}/.local/bin /home/${USER}/.local/share ${HERMES_HOME}/hermes-agent; \
    chmod -R a-w /home/${USER}/.local/bin /home/${USER}/.local/share ${HERMES_HOME}/hermes-agent;

USER ${USER}

# Wecom Bug fix:
#COPY --chown=${USER}:${GROUP} patches/wecom-websocket-silent-close.patch /tmp/wecom-websocket-silent-close.patch
#
#RUN git -C ${HERMES_HOME}/hermes-agent apply --check /tmp/wecom-websocket-silent-close.patch \
#    && git -C ${HERMES_HOME}/hermes-agent apply /tmp/wecom-websocket-silent-close.patch \
#    && grep -Fq 'raise RuntimeError("WeCom websocket closed (no message)")' \
#        ${HERMES_HOME}/hermes-agent/plugins/platforms/wecom/adapter.py \
#    && rm /tmp/wecom-websocket-silent-close.patch \

WORKDIR /workspace

EXPOSE 26707
VOLUME ["/home/${USER}/.hermes", "/workspace"]

# Keep the gateway process in the foreground so the container stays up.
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["hermes", "gateway", "run"]
