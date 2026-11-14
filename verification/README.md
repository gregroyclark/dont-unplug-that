# Container verification

Run from the repository root with Docker Engine/Desktop and Docker Compose v2+.
No host Swift, Node, JDK, Android SDK, or dependency install is needed.

```sh
docker compose --file verification/compose.yml up --build --abort-on-container-failure
docker compose --file verification/compose.yml down
```

The first command returns a failure if any suite fails. To run one suite, replace
`up --build --abort-on-container-failure` with `run --no-deps --build --rm swift`,
`worker`, `kotlin`, or `android-policy`. The full command runs suites sequentially
to bound peak memory; CI runs these same services independently.

| Service | Checks |
| --- | --- |
| swift | Shared contracts, analysis boundaries, account/session handling, repository recovery, sync, and app coordination; selected UI syntax parsing |
| worker | TypeScript and Vitest against isolated local D1/R2, including fault injection and migration fixtures |
| kotlin | Actual `StructuredGuide.kt` against Prompt beta4; routing/JSON checks; KSP schema provider generation, compilation, and service registration |
| android-policy | Existing manifest/backup rules and synthetic ELF/APK/AAB packaging regression tests |

Image builds download dependencies using the committed npm lockfile and pinned
Gradle/Kotlin/KSP/ML Kit versions. Gradle also enforces the committed transitive
dependency lock and SHA-256 verification metadata. Dockerfile-specific allowlists exclude the
application source, `.git`, credentials, and local configuration from those build
contexts. npm lifecycle scripts are disabled. The Kotlin compiler and KSP processor
execute only in the non-root container; the dependency build uses a generic seed
class to populate the offline cache. Downloaded Gradle, Android API 36 stubs, and
ML Kit archives have SHA-256 checks. Base images use multi-architecture digest pins.

Test containers run as UID 1000 with a read-only root, no network, no Linux
capabilities, `no-new-privileges`, and bounded CPU, memory, and process counts.
Only listed source/configuration paths are mounted read-only. Writable build
outputs and caches live in private tmpfs and disappear with the container. No
Docker socket, host home directory, signing material, or cloud credentials is
mounted. Nothing publishes, deploys, installs to a device, or accesses a real DB.

These are portable contract checks, not native acceptance. The Swift harness
substitutes platform services; UI is parsed, not type-checked or rendered.
The Kotlin harness does not build Skip/JNI, an APK, or run ML Kit inference.
Recovery file sharing still requires iOS/Android device acceptance. See
`App/ANALYSIS-READINESS.md` for the deferred native gates.

When changing dependencies, update the production declaration and corresponding
harness pins together, rebuild the image, and run the offline suite. Never mount
host dependency caches to bypass an offline failure. Do not run the scripts in
this directory directly on the host.

For an intentional Kotlin dependency update, regenerate `gradle.lockfile` and
`gradle/verification-metadata.xml` in an isolated dependency-only container using
Gradle's `--write-locks --write-verification-metadata sha256` options. Review those
changes before copying them back. Normal builds enforce the committed files and
must not regenerate them or disable verification to get a green result.
