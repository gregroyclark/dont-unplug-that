#!/usr/bin/env bash
# Run in a JDK container. Arguments: verified kotlinc script, Skip-generated Kotlin.
# Tests the exact generated function with platform doubles, not an Android runtime.
set -euo pipefail
compiler="$1"
generated="$2"
script_dir="$(cd "$(dirname "$0")" && pwd)"
test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT
cp "$script_dir/../Tests/AndroidCompatibility/kotlin/"*.kt "$test_dir/"
{
  printf '%s\n' 'package dont.unplug.that' 'import skip.lib.*' 'import skip.foundation.*' 'import android.graphics.Bitmap' 'import android.graphics.ImageDecoder' 'import android.net.Uri'
  sed -n '/^internal fun makeAndroidDerivative(/,$p' "$generated"
} > "$test_dir/Derivative.kt"
bash "$compiler" "$test_dir/"*.kt -include-runtime -d "$test_dir/checks.jar"
java -jar "$test_dir/checks.jar"
