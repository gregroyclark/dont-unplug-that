#!/usr/bin/env bash
set -euo pipefail
cd /tmp
curl --fail --location --retry 3 --output gradle.zip https://downloads.gradle.org/distributions/gradle-9.3.1-bin.zip
echo 'b266d5ff6b90eada6dc3b20cb090e3731302e553a27c5d3e4df1f0d76beaff06  gradle.zip' | sha256sum --check
mkdir -p /opt/gradle
cd /opt/gradle
jar xf /tmp/gradle.zip
mv gradle-9.3.1/* .
rmdir gradle-9.3.1
chmod +x bin/gradle
cd /tmp
curl --fail --location --retry 3 --output platform.zip https://dl.google.com/android/repository/platform-36_r02.zip
echo '37607369a28c5b640b3a7998868d45898ebcb777565a0e85f9acf36f29631d2e  platform.zip' | sha256sum --check
jar xf platform.zip android-36/android.jar
mv android-36/android.jar /opt/dependencies/android.jar
for module in genai-prompt genai-common; do
    curl --fail --location --retry 3 --output "$module.aar" "https://dl.google.com/dl/android/maven2/com/google/mlkit/$module/1.0.0-beta4/$module-1.0.0-beta4.aar"
done
echo '675192b6ba91334ddbfb8cc429a8afb94cba370d927d7dba79525818b7186f6d  genai-prompt.aar' | sha256sum --check
echo '2926c5e3f19fc679a0eba8cab2edadeb0c0f1ae2ba14de9bac6bd7a352ae5a56  genai-common.aar' | sha256sum --check
for module in genai-prompt genai-common; do
    jar xf "$module.aar" classes.jar
    mv classes.jar "/opt/dependencies/$module.jar"
done
rm gradle.zip platform.zip genai-prompt.aar genai-common.aar
