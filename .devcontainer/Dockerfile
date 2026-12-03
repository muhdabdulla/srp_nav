FROM mcr.microsoft.com/devcontainers/java:1-17-bookworm

ENV ANDROID_HOME=/opt/android-sdk
ENV ANDROID_SDK_ROOT=/opt/android-sdk

ENV PATH="${ANDROID_HOME}/cmdline-tools/latest/bin:${ANDROID_HOME}/platform-tools:${PATH}"

USER root

RUN apt-get update && apt-get install -y wget unzip curl git \
    && rm -rf /var/lib/apt/lists/*

RUN mkdir -p ${ANDROID_HOME}/cmdline-tools \
    && cd /tmp \
    && wget -q https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip -O android-tools.zip \
    && unzip -q android-tools.zip \
    && mkdir -p ${ANDROID_HOME}/cmdline-tools/latest \
    && mv cmdline-tools/* ${ANDROID_HOME}/cmdline-tools/latest/ \
    && rm -rf android-tools.zip cmdline-tools

RUN yes | sdkmanager --licenses && \
    sdkmanager \
    "platform-tools" \
    "platforms;android-35" \
    "build-tools;35.0.0"

RUN chown -R vscode:vscode ${ANDROID_HOME}

USER vscode

WORKDIR /workspaces
