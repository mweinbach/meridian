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
| `--archive FILE` | Install a package you already have |
| `--app-dir DIR` | Put the app somewhere else |
| `--uninstall` | Disconnect the agents and remove the app and the command |

Projects are never touched, including by `--uninstall`.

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

**Six skills.** Each is short and points to more detail, so an agent reads only what the job needs.

| Skill | Covers |
| --- | --- |
| `meridian` | Projects, units, the render and check loop, finding operations |
| `meridian-modeling` | Polygon edits, forms, growth, scatter, textures, materials, skies |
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

The package is signed ad hoc by default. That is enough for `install.sh`, because `curl` does not mark its downloads as quarantined. An app downloaded in a browser is blocked by macOS unless it is signed with a Developer ID and notarized:

```sh
MERIDIAN_SIGN_IDENTITY="Developer ID Application: NAME (TEAM)" MERIDIAN_NOTARY_PROFILE=PROFILE script/package.sh
```

### Release on GitHub

Run the [release workflow](../.github/workflows/release.yml) by hand from `main`, with **Start a draft release of this version** ticked. It builds the package, signs it with the Developer ID, has Apple notarize it, installs it once on the runner and attaches it to a draft release of `EngineVersion.current`. Publish the draft to make it the one `install.sh` downloads; GitHub creates the tag, such as `v2.1.0`, at that moment. Leave the box unticked to get a signed package without a release.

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
