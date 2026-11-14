#!/usr/bin/env bash
# Prefer the reproducible offline harness in verification/README.md.
# This lower-level runner remains available for an already prepared JDK container.
# Run in an isolated JDK container with a reviewed dependency directory:
# Kotlin compiler/stdlib 2.4.0 (+ compiler runtime jars), coroutines 1.10.2,
# genai-prompt/common beta4 classes.jar files named genai-prompt.jar/genai-common.jar,
# genai-schema alpha1, Android API 36 android.jar, and org.json 20250517.
# This checks the Kotlin API boundary and routing, not KSP, JNI, or device inference.
set -euo pipefail
deps="$1"
script_dir="$(cd "$(dirname "$0")" && pwd)"
test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT
classpath="$deps/kotlin-stdlib-2.4.0.jar:$deps/genai-prompt.jar:$deps/genai-common.jar:$deps/genai-schema-1.0.0-alpha1.jar:$deps/android.jar:$deps/json-20250517.jar:$deps/kotlinx-coroutines-core-jvm-1.10.2.jar"
java -cp "$deps/*" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -classpath "$classpath" \
    "$script_dir/../Sources/DontUnplugThat/Skip/StructuredGuide.kt" \
    "$script_dir/../Tests/StructuredGuide/StructuredGuideChecks.kt" -d "$test_dir/checks.jar"
# Android's stub jar is compile-only; use the real JSON implementation for checks.
java -cp "$test_dir/checks.jar:$deps/json-20250517.jar:$deps/kotlin-stdlib-2.4.0.jar:$deps/kotlinx-coroutines-core-jvm-1.10.2.jar:$deps/genai-schema-1.0.0-alpha1.jar" \
    dont.unplug.that.StructuredGuideChecksKt
