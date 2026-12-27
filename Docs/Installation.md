# Install Meridian and connect your agents

The installer sets up Meridian Studio and the `meridian` command. One more command gives Claude Code, Codex and OpenCode the Meridian tools and skills. You need an Apple silicon Mac with macOS 14 or newer.

## Install

Before the first GitHub release, use a checkout with Xcode installed, or [check a local candidate](#check-the-package-locally) without changing your installation. To build and install from the checkout:

```sh
./install.sh --build
```

On a Mac without Xcode, use a published release. For a prerelease, specify its version with `--version 2.1.0` (replace this example with the actual version). An unversioned download follows GitHub's latest release, which can exclude betas.

```sh
curl -fsSL https://raw.githubusercontent.com/mweinbach/meridian/main/install.sh | bash
```

Downloads require a Developer ID Application signature and Gatekeeper approval before any packaged command runs. No release is published by the local checks below. Use `--archive` only with a trusted local build or add `--require-release` for a distribution archive. The sidecar detects corruption and wrong filenames. Compare the reported SHA-256 and signing team with the release owner's record.

`--agents` takes `all` or a list such as `claude,codex`. Leave it out to install the app and the command only. The installer checks the package against its checksum and code signature, puts `Meridian Studio.app` in `/Applications` (or `~/Applications` if that is not writable) and links `~/.local/bin/meridian` to the engine inside it. Run it again to update.

| Option | Effect |
| --- | --- |
| `--version X.Y.Z` | Install a release other than the latest |
| `--archive FILE` | Install a local package. Keep the matching `FILE.sha256` beside it with both original filenames |
| `--require-release` | Apply the download signature and Gatekeeper checks to a local archive |
| `--app-dir DIR` | Install, update or remove only the copy in this directory |
| `--uninstall` | Disconnect the agents and remove the app and the command |
| `--uninstall --keep-agents` | Remove the app and its command without changing agent configuration |

Quit Studio before updating or removing it. If the installer cannot link the command, it restores the previous app. Removing a copy leaves projects and commands pointing to other copies alone. Agent connections are removed only when the command points to the copy being removed.

To roll back a working installation, quit Studio and run the installer again with the previous archive and its checksum, or pin a published version with `--version`. Use the same `--app-dir` as before. Keep project backups when trying a new beta. The installer changes the application and launcher, and cannot reverse edits saved in a newer document format.

### Try the bundled examples

In an empty writable directory, use the installed command and the examples in the app. Adjust the path for a different installation directory.

```sh
examples="/Applications/Meridian Studio.app/Contents/Resources/Examples"
~/.local/bin/meridian run "$examples/smoke.jsonl"
~/.local/bin/meridian run "$examples/KeyedColliders.jsonl"
~/.local/bin/meridian run "$examples/GeometryNodes.jsonl"
~/.local/bin/meridian bundle GeometryNodes.scene.json "Portable Scene"
```

These cover a tiny software render, a 60 Hz physics handoff and a procedural scene. Move the exported folder as a unit. The app also carries the Meridian and ufbx license texts in `Contents/Resources`.

## Connect agents

In Studio, choose **Meridian Studio > Connect Agents** and press **Connect All**. In a shell:

```sh
meridian agents                     # what is installed and what is connected
meridian agents install             # every agent found on this Mac
meridian agents install codex       # one agent
meridian agents remove claude
```

Start a new session in the agent afterwards, then ask for what you want: "Use Meridian to make a three second shot of a ball rolling off a table."

| Agent | What `install` does |
| --- | --- |
| Claude Code | Adds the bundled folder as a plugin marketplace and installs the `meridian` plugin from it |
| Codex | The same, with Codex's own plugin commands |
| OpenCode | Adds the `meridian` server to the global configuration and copies the skills to `~/.config/opencode/skills` |

Each agent starts the engine through `~/.local/bin/meridian`, so updating the app updates all of them. Set `MERIDIAN_BIN` in the agent's environment to use another build. The server works in the folder the agent session was opened in.

Meridian only replaces or removes what it put there. If `~/.local/bin/meridian` belongs to another program, or OpenCode already has a skill of the same name, the command stops and names the file.

### Approval prompts

Agents ask before they run tools that can change files. Read-only Meridian tools and ones that only edit the open scene are marked as such, so most agents run those freely. `runTool`, `runScript`, `render`, `save` and `load` are not, because they can replace a file or the open scene.

Codex rejects a tool instead of asking when it runs with approvals turned off, as `codex exec` does. To let it use every Meridian tool without asking, add this to `~/.codex/config.toml`:

```toml
[plugins."meridian@meridian".mcp_servers.meridian]
default_tools_approval_mode = "approve"
```

In Claude Code, choose to always allow a tool when it asks, or add `mcp__plugin_meridian_meridian` to the allowed permissions in its settings.

### Check an installation

```sh
meridian doctor
```

It checks the engine, Metal, the player, the bundled skills and guides and the launcher, then starts the server the way an agent does and counts its tools. Any line that starts with `FAIL` says what to do.

## What an agent gets

**Seven skills.** Each is short and points to more detail, so an agent reads only what the job needs.

| Skill | Covers |
| --- | --- |
| `meridian` | Projects, units, the render and check loop, finding operations |
| `meridian-modeling` | Polygon edits, forms, growth, scatter, textures, materials, skies |
| `meridian-sculpting` | Sculpting brushes, remeshing, retopology, UV editing, detail baking, surface painting |
| `meridian-animation` | Keys and curves, rigs, generated motion, IK, routes, ragdoll bakes |
| `meridian-physics` | Bodies, joints, cloth, rope, soft bodies, fracture, water, contact sound |
| `meridian-film` | Cameras, shots, edits, captions, render jobs, USD, GLB, EDL and OTIO |
| `meridian-game` | Player, missions, triggers, movers, weather, replays, packaging |

**A compact tool list.** The engine has over 180 operations, and their full schemas take about 400 KB of an agent's context. `meridian mcp --tools compact`, which the plugin uses, lists 22 common operations and two more tools in about 30 KB. `findTools` searches the rest by words such as "hinge motor" and returns exact schemas. `runTool` calls any operation by name. `meridian mcp` without the option still lists everything.

**The guides.** `meridian docs` lists every guide in this folder and `meridian docs Joints` prints one, so an agent needs no checkout.

## Change or package it

The plugin lives in [plugins/meridian](../plugins/meridian), and Claude Code and Codex share it. Every `jsonl` block in a skill is a recipe that must run. Check them after editing a skill or an operation:

```sh
swift build -c release --product meridian
swift build -c release --product meridian-metal
script/check-skills.sh                      # or name one, such as meridian-film
script/check-skills.sh --keep meridian-film # keep the projects and look at the renders
```

`script/package.sh` builds the app and writes `dist/Meridian-<version>-macos-arm64.tar.gz` with its checksum. It runs the recipes first and stops if one fails. Change `MeridianVersion.current` in `Sources/Meridian/MeridianVersion.swift` and the two plugin manifests together. Packaging checks the CLI, Studio and Metal versions before staging.

### Check the package locally

Run from the same revision used to build the candidate on Apple silicon, macOS 14 or newer. The fastest check needs no build. It sends a tiny, incomplete archive, a wrong version, corrupt bytes and a missing checksum through the actual installer. It also removes `shasum` from a temporary command search path. Each case must stop for the expected reason and leave the installation alone.

```sh
script/check-package.sh --fixtures
```

For a prepared candidate, keep the original archive and its `.sha256` together. This path needs no build, signing identity or GitHub release. Save stdout for the report and keep stderr visible for diagnostics.

```sh
candidate=dist/Meridian-2.1.0-macos-arm64.tar.gz
script/check-package.sh "$candidate" > "$candidate.preflight.txt"
cat "$candidate.preflight.txt"
```

To build and discard an ad hoc candidate with Xcode, run `script/check-package.sh` without arguments. It builds three release products with up to three jobs, ignores signing and notary settings, and skips the render recipes. To retain an archive, run `script/package.sh` separately.

The check creates a private home, application directory, CLI link and workspace. It runs outside the checkout with the system search path. `--app-dir` alone would still change the normal CLI link. The check never connects agents or opens a window. It removes its temporary copies on exit.

* The report records the filename, SHA-256, Mac version and signing details. It checks the app bundle, arm64 executables, CLI link, versions of Studio, CLI, Metal and both plugins, guides, licenses, skills and the bundled server's version and tools. Studio and Metal use `--version` and `--help`.
* The installed CLI runs the three shipped examples and reopens a scene after the bundle moves. A local file mirror exercises the versioned download without contacting GitHub. The installer must reject missing or bad checksums, restore the app after a launcher conflict, replace the app successfully and remove only the requested copy while preserving projects.
* With one candidate the update uses the same version. For an actual downgrade and upgrade, supply a compatible earlier archive and sidecar with `script/check-package.sh --previous "$older" "$candidate"`. Both archives must support these version checks. The earlier package is used only in the temporary installation.
* A failure exits nonzero and records `FAIL` with the stage. Review every `SKIP`. A passing local run permits an ad hoc signature. For a distribution candidate use `script/check-package.sh --release "$candidate"` with Xcode installed. This requires Developer ID and Gatekeeper checks before running the payload, then validates the stapled Apple ticket from the unpacked app. With `--release --previous`, both archives must pass the distribution install checks.

Before sharing a beta, test a downloaded copy in a fresh macOS account on the oldest supported system. Check first launch through Finder, create and reopen a project, and play it with Metal. Record the OS, hardware, version, team and digest alongside the report. The isolated shell preflight cannot verify the interactive session or the download quarantine path.

### Release on GitHub

Before the first binary release, confirm that the `xcode-27` runner is an Apple silicon Mac with Xcode 27 and that the version tag is unused. Run the skill recipes on a Mac with Metal ray tracing. The release job skips them.

Run the [release workflow](../.github/workflows/release.yml) by hand from `main`. With both options off, it produces an ad hoc test artifact. **Sign and notarize** requests a stapled Developer ID candidate. A second Mac on macOS 26 downloads the exact artifact, runs the isolated rejection fixtures and checks the package against the same commit. Signed runs require `--release`. Download the archive and sidecar from `meridian-macos-arm64` and the report from `meridian-preflight`. The report is retained even when a check fails. Only a successful check of that digest counts.

Only select **Start an unpublished draft** when ready to prepare a GitHub release. It also requests signing and notarization. Only the draft job has repository write access. It depends on successful verification and checks the digest again before attaching the two files. No workflow step publishes the draft. Review the signing team, commit, report, notes, beta designation and both assets before a separate manual publication decision. The tag, such as `v2.1.0`, must correspond to the verified commit and version. The installer expects `Meridian-2.1.0-macos-arm64.tar.gz` and `Meridian-2.1.0-macos-arm64.tar.gz.sha256` under that release.

The signing secrets live in the repository's `release` environment, which only `main` can use. Keep it that way: a tag or another branch brings its own copy of the workflow and its scripts, and could read the secrets. Anyone who can push to `main` can use them too. The secrets are:

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12` | The Developer ID Application certificate with its private key, as base64 |
| `DEVELOPER_ID_P12_PASSWORD` | The password chosen when that file was exported |
| `NOTARY_KEY` | The text of an App Store Connect API key (`.p8`) with the Developer role |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | The identifiers shown beside the key |

The certificate and the key expire or can be revoked. Replace the secrets when that happens; nothing in the repository changes.
