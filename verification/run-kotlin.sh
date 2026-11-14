#!/usr/bin/env bash
set -euo pipefail
test "$(id -u)" != 0
mkdir -p /tmp/checks/src/main/kotlin /tmp/gradle-home
cp -a /opt/gradle-cache/. /tmp/gradle-home/
cp -a /opt/checks/. /tmp/checks/
cp /source/StructuredGuide.kt /source/StructuredGuideChecks.kt /tmp/checks/src/main/kotlin/
# Keep this standalone harness aligned with the production Skip declaration.
for dependency in 'genai-prompt:1.0.0-beta4' 'genai-schema:1.0.0-alpha1' 'genai-schema-compiler:1.0.0-alpha1' 'version "2.3.6"'; do
    grep -Fq "$dependency" /source/skip.yml
done
cd /tmp/checks
/opt/gradle/bin/gradle --offline --no-daemon --dependency-verification=strict routingChecks
# Compilation alone can succeed even if KSP is accidentally disconnected.
for payload in AndroidGuidePayload AndroidGuideItem; do
    test -n "$(find build/generated/ksp/main/kotlin -name "*${payload}*" -print -quit)"
    test -n "$(find build/classes/kotlin/main -name "*${payload}*Provider*.class" -print -quit)"
    grep -R -q "$payload" build/generated/ksp/main/resources/META-INF/services
done
echo 'KSP generated providers, compiled classes, and service registrations verified'
