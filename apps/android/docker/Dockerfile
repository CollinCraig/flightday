FROM eclipse-temurin:17-jdk-jammy
RUN apt-get update && apt-get install -y --no-install-recommends curl unzip python3 nodejs && rm -rf /var/lib/apt/lists/*
ENV ANDROID_HOME=/android-sdk ANDROID_SDK_ROOT=/android-sdk GRADLE_USER_HOME=/gradle-cache
RUN mkdir -p /android-sdk/cmdline-tools && curl -fsSL https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip -o /tmp/tools.zip && unzip -q /tmp/tools.zip -d /android-sdk/cmdline-tools && mv /android-sdk/cmdline-tools/cmdline-tools /android-sdk/cmdline-tools/latest && rm /tmp/tools.zip
RUN yes | /android-sdk/cmdline-tools/latest/bin/sdkmanager --licenses >/dev/null && /android-sdk/cmdline-tools/latest/bin/sdkmanager 'platforms;android-36' 'build-tools;36.0.0' 'platform-tools'
ENV PATH=/android-sdk/build-tools/36.0.0:/android-sdk/platform-tools:/android-sdk/cmdline-tools/latest/bin:$PATH
# Ubuntu's bundled Node is too old for the shared fixture copier's node: imports.
COPY --from=node:22-bullseye-slim /usr/local/bin/node /usr/local/bin/node
