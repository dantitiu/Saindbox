# AI Sandbox Experiment

Experiment with setting up and running a sandbox environment to run AI agents.

### Setup:

1. Install Podman: https://podman.io
2. Once you have the Podman VM running, run `build-sandbox.sh`. If the image is successfully built, you only need to run this once.
3. Run `run-sandbox.sh` to start the container and get into the sandbox terminal.
4. Run `claude` or `clauded` (dangerously skips permissions) and follow the instructions.

### Java:
The image ships two JDKs under `/usr/lib/jvm`:
- **JDK 21** (Eclipse Temurin, `/usr/lib/jvm/temurin-21-jdk`) is the default: `JAVA_HOME` and `PATH` point to it, so Gradle and `java` use it.
- **JDK 17** (Debian OpenJDK) is kept for projects that pin a JDK 17 toolchain; Gradle's toolchain auto-detection finds both.

To pick up a newer JDK 21 update, rebuild with `build-sandbox.sh`; the `JDK21_IMAGE` build arg in the `Containerfile` can pin an exact Temurin tag.

### GitLab CLI:
`glab` is installed from the official GitLab release `.deb` (Debian bookworm doesn't package it). The version and per-architecture SHA-256 are pinned by the `GLAB_*` build args in the `Containerfile`; to upgrade, bump all three using the release's `checksums.txt`, then rebuild. Run `glab auth login` inside the container (the login lives in the container, like the Claude Code login).

Android SDK cmdline-tools are pinned the same way by `ANDROID_CMDLINE_TOOLS_BUILD` and `ANDROID_CMDLINE_TOOLS_SHA1` in the `Containerfile` (SHA-1, because that is the only checksum Google's SDK repository XML publishes). To upgrade, take both values for the newest `cmdline-tools;X.Y` linux archive from `https://dl.google.com/android/repository/repository2-3.xml`. The SDK packages installed afterwards by `sdkmanager` are verified by `sdkmanager` itself.

### Updating the image:
The container is kept between runs and stays pinned to the image and mounts it was created from, so rebuilding the image or adding a bridge repo doesn't change an existing container.
After running `build-sandbox.sh` again, or when a bridge mount is missing, `run-sandbox.sh` detects it and offers to recreate the container (or run `run-sandbox.sh --recreate` to skip the prompt).
Anything stored only inside the container, such as the Claude Code login, is lost and must be set up again.
Once no container uses the old image, remove it with `podman image prune`.

### Sharing code with the Sandbox:
Each project has its own bare "bridge" repo in `${SANDBOX_FOLDER}` and a matching folder in the container's workspace:

| Project | Bridge on host | Mounted in container | Workspace folder |
|---------|----------------|----------------------|------------------|
| Kit     | `kit-bridge.git` | `/kit-bridge.git` | `/workspace/kit` |
| TTS     | `tts-bridge.git` | `/tts-bridge.git` | `/workspace/tts` |
| Vision  | `vision-bridge.git` | `/vision-bridge.git` | `/workspace/vision` |

In each workspace folder the bridge is already set up as the `origin` remote.

1. From your host working repository add the git remote for the matching sandbox bridge:
   - run in Terminal: `git remote add sandbox ${SANDBOX_FOLDER}/kit-bridge.git` # or tts-bridge.git / vision-bridge.git
2. Push the branch you want the agent to run on:
   - run in Terminal, e.g. `git push sandbox develop` # change develop to your desired branch name
3. From the VM / Container terminal, in the workspace folder of your choice, fetch and checkout the working branch: 
   - `git fetch --all --prune`
   - `git checkout -b feature/ai-work develop` # change branch names to your desired ones

### Retrieving the changes from Sandbox:
Once the agent finished work and committed the changes:
1. From the VM / Container, push changes to the git bridge: `git push origin feature/ai-work`
2. From the host working repository, fetch the changes: `git fetch sandbox --prune`
3. Diff the changes with your working tree to selectively apply them or cherry-pick the whole commit. 
