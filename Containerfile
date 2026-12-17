# ---- JDK 21 source stage ----
# Debian bookworm only packages OpenJDK 17, so JDK 21 is taken from the official multi-arch
# Eclipse Temurin image (amd64 and arm64, so it works on the ARM Podman VM too).
# Bump the tag (e.g. 21.0.x_y-jdk) to pin an exact build; "21-jdk" tracks the latest 21 update.
ARG JDK21_IMAGE=docker.io/library/eclipse-temurin:21-jdk
FROM ${JDK21_IMAGE} AS jdk21

FROM docker.io/library/debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive

# ---- System packages ----
# openjdk-17 stays installed for projects that pin a JDK 17 toolchain; JDK 21 (below) is the
# default JDK. unzip/wget are needed by sdkmanager.
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      wget \
      unzip \
      bash \
      zsh \
      git \
      less \
      jq \
      nano \
      ripgrep \
      fzf \
      openssh-client \
      vim-tiny \
      procps \
      openjdk-17-jdk-headless \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# ---- x86_64 runtime for NDK/CMake host tools on arm64 ----
# The SDK's NDK (clang, lld) and CMake/Ninja are prebuilt for Linux x86_64 only. The Podman VM
# already runs foreign binaries through its binfmt_misc QEMU handler, but they also need the
# x86_64 loader and libs inside the image, or they fail with:
#   qemu-x86_64-static: Could not open '/lib64/ld-linux-x86-64.so.2'
# Debian multiarch provides them. No-op on amd64 hosts. Expect emulated tools to run several
# times slower than native.
RUN set -eux; \
    if [ "$(dpkg --print-architecture)" = "arm64" ]; then \
        dpkg --add-architecture amd64; \
        apt-get update; \
        apt-get install -y --no-install-recommends libc6:amd64 libstdc++6:amd64 zlib1g:amd64; \
        apt-get clean; rm -rf /var/lib/apt/lists/*; \
        test -e /lib64/ld-linux-x86-64.so.2; \
    fi

# ---- Non-root user matching the host UID/GID (pass via build args) ----
ARG USERNAME=sandbox
ARG USER_UID=1000
ARG USER_GID=1000

RUN set -eux; \
    if getent group "${USER_GID}" >/dev/null; then \
        :; \
    else \
        groupadd --gid "${USER_GID}" "${USERNAME}"; \
    fi; \
    useradd --uid "${USER_UID}" --gid "${USER_GID}" -m -s /bin/zsh "${USERNAME}"; \
    mkdir -p /workspace "/home/${USERNAME}/.claude"; \
    chown -R "${USERNAME}:${USER_GID}" /workspace "/home/${USERNAME}/.claude"

# ---- JDK 21 (default JDK) ----
# Installed under /usr/lib/jvm next to the Debian JDK 17, so Gradle's toolchain auto-detection
# finds both, and the path is the same on amd64 and arm64. JAVA_HOME and PATH make it the JDK
# used by Gradle, sdkmanager and any shell.
ENV JAVA_HOME=/usr/lib/jvm/temurin-21-jdk
COPY --from=jdk21 /opt/java/openjdk ${JAVA_HOME}
ENV PATH="${JAVA_HOME}/bin:${PATH}"
RUN java -version && javac -version

# ---- GitLab CLI (glab) ----
# Debian bookworm has no glab package and GitLab runs no apt repo, so the official .deb is taken
# from the GitLab release (gitlab.com/gitlab-org/cli/-/releases). Version and per-arch SHA-256
# are pinned: to bump, change all three ARGs, using the values from that release's checksums.txt.
# The .deb only depends on git, which is installed above.
ARG GLAB_VERSION=1.140.0
ARG GLAB_SHA256_AMD64=ae615c2ab15169ab257f757732c52bf41ec884214d50281e03200bd70f2e0ede
ARG GLAB_SHA256_ARM64=4c9e0359204ad51558b5c4fc8540b5b6c85681c2eec1da54585f23e815f16a0a
RUN set -eux; \
    ARCH="$(dpkg --print-architecture)"; \
    case "${ARCH}" in \
        amd64) GLAB_SHA256="${GLAB_SHA256_AMD64}" ;; \
        arm64) GLAB_SHA256="${GLAB_SHA256_ARM64}" ;; \
        *) echo "Unsupported architecture for glab: ${ARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/glab.deb \
        "https://gitlab.com/gitlab-org/cli/-/releases/v${GLAB_VERSION}/downloads/glab_${GLAB_VERSION}_linux_${ARCH}.deb"; \
    echo "${GLAB_SHA256}  /tmp/glab.deb" | sha256sum -c -; \
    dpkg -i /tmp/glab.deb; \
    rm /tmp/glab.deb; \
    glab --version

# ---- Android SDK ----
# Bump ANDROID_API_LEVEL here when you move to a new platform version.
ARG ANDROID_HOME=/opt/android-sdk
ARG ANDROID_API_LEVEL=35
ARG ANDROID_BUILD_TOOLS_VERSION=35.0.0
ARG ANDROID_NDK_VERSION=28.0.13004108
ARG CMAKE_VERSION=3.22.1

ENV ANDROID_HOME=${ANDROID_HOME}
ENV ANDROID_SDK_ROOT=${ANDROID_HOME}
ENV PATH="${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools:${PATH}"

# Download cmdline-tools as root, install SDK packages as root into /opt.
# The directory is made world-readable so the non-root user can invoke sdkmanager/gradle.
# Pinned to cmdline-tools 20.0, the last release whose sdkmanager is pure Java. Newer releases
# turn sdkmanager into a shim for the native Android CLI ("android" binary), which Google ships
# for Linux x86_64 only, so it can't run on the arm64 Podman VM. Don't bump past 20.0 (and don't
# run "sdkmanager --update", which would) until Android CLI ships for linux arm64.
# To bump, take the build number and <checksum> (SHA-1, the only hash Google publishes there) of
# the cmdline-tools linux archive in https://dl.google.com/android/repository/repository2-3.xml.
# Google ships the zip with a top-level folder called "cmdline-tools"; rename to "latest"
# so sdkmanager's self-update mechanism works correctly.
ARG ANDROID_CMDLINE_TOOLS_BUILD=14742923
ARG ANDROID_CMDLINE_TOOLS_SHA1=48833c34b761c10cb20bcd16582129395d121b27
RUN set -eux; \
    : "${ANDROID_CMDLINE_TOOLS_BUILD:?must be set}" "${ANDROID_CMDLINE_TOOLS_SHA1:?must be set}"; \
    mkdir -p "${ANDROID_HOME}/cmdline-tools"; \
    curl -fsSL -o /tmp/cmdline-tools.zip \
        "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_BUILD}_latest.zip"; \
    echo "${ANDROID_CMDLINE_TOOLS_SHA1}  /tmp/cmdline-tools.zip" | sha1sum -c -; \
    unzip -q /tmp/cmdline-tools.zip -d "${ANDROID_HOME}/cmdline-tools"; \
    mv "${ANDROID_HOME}/cmdline-tools/cmdline-tools" "${ANDROID_HOME}/cmdline-tools/latest"; \
    rm /tmp/cmdline-tools.zip; \
    chmod -R a+rX "${ANDROID_HOME}"

# Accept licenses and install the required SDK components.
# --no_https is omitted intentionally; the image build environment has outbound HTTPS.
# Give the sandbox user full ownership of the SDK so that sdkmanager can still
# be invoked at runtime (e.g. to install extra packages) without sudo.
RUN yes | sdkmanager --licenses >/dev/null && \
    sdkmanager \
      "platform-tools" \
      "platforms;android-${ANDROID_API_LEVEL}" \
      "build-tools;${ANDROID_BUILD_TOOLS_VERSION}" \
      "ndk;${ANDROID_NDK_VERSION}" \
      "cmake;${CMAKE_VERSION}" && \
    chown -R "${USERNAME}:${USER_GID}" "${ANDROID_HOME}"

# NDK home is a versioned subdirectory; expose it explicitly for CMake / AGP.
ENV ANDROID_NDK_HOME="${ANDROID_HOME}/ndk/${ANDROID_NDK_VERSION}"

# Pre-warm the Gradle wrapper download cache directory so first build is faster.
RUN mkdir -p /opt/gradle-cache && chmod -R a+rwX /opt/gradle-cache

# Point Gradle at the shared cache volume (see run-sandbox.sh for the mount).
# This avoids re-downloading dependencies every time the container is rebuilt.
ENV GRADLE_USER_HOME=/opt/gradle-cache
# Robolectric's native runtime has no linux-aarch64 binary (Podman on Apple Silicon
# runs an ARM VM). Force the pure-JVM runtime, which is functionally identical.
ENV GRADLE_OPTS="-Drobolectric.usePreinstrumentedJars=false"

ENV DEBIAN_FRONTEND=""

ENV SHELL=/bin/zsh
ENV EDITOR=vim
ENV VISUAL=vim

WORKDIR /workspace

# ---- Entrypoint ----
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod 0755 /usr/local/bin/entrypoint.sh
# Git fancyness
COPY git-completion.bash /usr/local/bin/git-completion.bash
RUN chmod 0755 /usr/local/bin/git-completion.bash

USER ${USERNAME}
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["zsh", "-l"]

# ---- Claude Code (native installer) ----
# Put the install location on PATH *before* installing: the installer checks PATH and warns
# that ~/.local/bin is missing otherwise. ENV covers non-login execs, .zshrc covers login shells.
ENV PATH="/home/${USERNAME}/.local/bin:${PATH}"
ARG CLAUDE_CODE_CHANNEL=latest
RUN curl -fsSL https://claude.ai/install.sh | bash -s ${CLAUDE_CODE_CHANNEL}

RUN echo 'export PATH="${HOME}/.local/bin:${PATH}"' >> /home/${USERNAME}/.zshrc
RUN echo 'export JAVA_HOME=/usr/lib/jvm/temurin-21-jdk' >> /home/${USERNAME}/.zshrc
RUN echo 'export PATH="${JAVA_HOME}/bin:${PATH}"' >> /home/${USERNAME}/.zshrc
RUN echo 'export ANDROID_HOME=/opt/android-sdk'    >> /home/${USERNAME}/.zshrc
RUN echo 'export ANDROID_SDK_ROOT=/opt/android-sdk' >> /home/${USERNAME}/.zshrc
RUN echo 'export ANDROID_NDK_HOME=/opt/android-sdk/ndk/28.0.13004108' >> /home/${USERNAME}/.zshrc
RUN echo 'export GRADLE_USER_HOME=/opt/gradle-cache' >> /home/${USERNAME}/.zshrc
RUN echo 'export PATH="${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools:${PATH}"' >> /home/${USERNAME}/.zshrc
RUN echo "alias clauded='claude --dangerously-skip-permissions'" >> /home/${USERNAME}/.zshrc
RUN echo "alias gitfet='git fetch --all --prune'" >> /home/${USERNAME}/.zshrc
# Add autocompletion to git
RUN echo "zstyle ':completion:*:*:git:*' script /usr/local/bin/git-completion.bash" >> /home/${USERNAME}/.zshrc
RUN echo 'autoload -Uz compinit && compinit' >> /home/${USERNAME}/.zshrc
