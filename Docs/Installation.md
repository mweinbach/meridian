# Install Meridian and connect your agents

The installer sets up Meridian Studio and the `meridian` command. One more command gives Claude Code, Codex and OpenCode the Meridian tools and skills. You need an Apple silicon Mac with macOS 14 or newer.

## Install

From a checkout, with Xcode installed:

```sh
./install.sh --build --agents all
```

From a published release, without a checkout:

```sh
curl -fsSL https://raw.githubusercontent.com/mweinbach/meridian/main/install.sh | bash -s -- --agents all
```

The download form needs a release on GitHub. Without one it stops and says so.

`--agents` takes `all` or a list such as `claude,codex`. Leave it out to install the app and the command only. The installer checks the package against its checksum and code signature, puts `Meridian Studio.app` in `/Applications` (or `~/Applications` if that is not writable) and links `~/.local/bin/meridian` to the engine inside it. Run it again to update.

| Option | Effect |
| --- | --- |
| `--version X.Y.Z` | Install a release other than the latest |
| `--archive FILE` | Install a local package. Keep the matching `FILE.sha256` beside it with both original filenames |
| `--app-dir DIR` | Install, update or remove only the copy in this directory |
| `--uninstall` | Disconnect the agents and remove the app and the command |
| `--uninstall --keep-agents` | Remove the app and its command without changing agent configuration |

Quit Studio before updating or removing it. If the installer cannot link the command, it restores the previous app. Removing a copy leaves projects and commands pointing to other copies alone. Agent connections are removed only when the command points to the copy being removed.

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

`script/package.sh` builds the app and writes `dist/Meridian-<version>-macos-arm64.tar.gz` with its checksum. It runs the recipes first and stops if one fails. The version comes from `EngineVersion.current`, and both plugin manifests must match it.

### Check the package locally

On an Apple silicon Mac with Xcode, run this from the checkout:

```sh
script/check-package.sh
```

This builds the three release products with up to three jobs, signs ad hoc and writes a temporary archive and SHA-256 file. It skips the render recipes and ignores signing and notary settings. To check an existing archive against this checkout, pass its path instead:

```sh
script/check-package.sh dist/Meridian-2.1.0-macos-arm64.tar.gz
```

The check uses a temporary home, applications folder and workspace. It verifies the checksum, signature, bundle versions and CLI link. It starts the Studio and Metal executables with `--help` without opening windows, saves and reloads a tiny scene, reads an installed guide and checks the agent resources. It also starts the bundled MCP server and requests its tool list. A local file mirror exercises the versioned download path, checksum rejection and update. The check tests rollback and removal with `--keep-agents`, then deletes the temporary files. It never connects an agent.

Use the ad hoc package for local testing. A public release needs a Developer ID signature and Apple notarization:

```sh
MERIDIAN_SIGN_IDENTITY="Developer ID Application: NAME (TEAM)" MERIDIAN_NOTARY_PROFILE=PROFILE script/package.sh
```

### Release on GitHub

Before the first binary release, confirm that the `xcode-27` runner is an Apple silicon Mac with Xcode 27 and that the version tag is unused. Run the skill recipes on a Mac with Metal ray tracing. The release job skips them.

Run the [release workflow](../.github/workflows/release.yml) by hand from `main`. Leave **Start a draft release of this version** unticked for a signed artifact only. The job signs, notarizes and staples the app, then runs the same preflight on the final archive with `--release`. It also checks the Developer ID signature, stapled ticket and Gatekeeper assessment. A failed check stops the release.

Tick the box to attach the verified archive and checksum to a draft. Check both assets before publishing it as the latest release. The tag, such as `v2.1.0`, must correspond to the same commit and version. The installer looks for `Meridian-2.1.0-macos-arm64.tar.gz` and `Meridian-2.1.0-macos-arm64.tar.gz.sha256` under that release.

```sh
gh workflow run release.yml --ref main -f draft=true
```

The signing secrets live in the repository's `release` environment, which only `main` can use. Keep it that way: a tag or another branch brings its own copy of the workflow and its scripts, and could read the secrets. Anyone who can push to `main` can use them too. The secrets are:

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12` | The Developer ID Application certificate with its private key, as base64 |
| `DEVELOPER_ID_P12_PASSWORD` | The password chosen when that file was exported |
| `NOTARY_KEY` | The text of an App Store Connect API key (`.p8`) with the Developer role |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | The identifiers shown beside the key |

The certificate and the key expire or can be revoked. Replace the secrets when that happens; nothing in the repository changes.
