# nixrecord

nixrecord is a set of Nix modules around OBS Studio. It renders OBS's own on-disk profile and scene-collection files from Nix options instead of hand-editing them, catalogues the packages a capture host needs, and declares two cluster-side applications into the nixk3s app grammar. OBS remains the capture and encode engine; the modules generate configuration and package selections, and do not drive a running OBS instance.

The repository is part of the nix* family. It owns capture of real-world sources (camera, microphone, line input, capture card, a live performance) and the encode policy for the recording. Screen, window and region capture are out of scope and belong to the repository owning the display surface, as stated in the flake description. The cluster plane covers the publishing and playout side of the same subject.

## Flake outputs

| Output | Contents |
|---|---|
| `homeManagerModules.nixrecord`, `.default`, `.install` | `home/nixrecord.nix`: generates OBS profile and scene files under the XDG config directory (whole-file by default; `converge = true` profiles converge key by key at activation instead). Installs nothing. |
| `nixosModules.nixrecord`, `.default`, `.install` | Imports `modules/nixos.nix` (installs `nixrecord.package` when `nixrecord.enable` is true) and `modules/nixos-catalogue.nix` (installs the selected catalogue entries into `environment.systemPackages`). |
| `systemManagerModules.nixrecord`, `.default`, `.install` | `modules/system-manager.nix`: writes OBS and VAAPI driver package names into `nixarch.packages.pacman` when `nixrecord.install.enable` is true, and exposes the catalogue selections and resolved package lists. |
| `nixidyModules.nixrecord`, `.default` | `nixk3s.lib.mkConsumerModule { namespace = "nixrecord"; catalogue = self.lib.applications; }`: the cluster declaration surface. |
| `lib.applications` | The cluster catalogue from `lib/applications.nix`. |
| `checks` | Five checks (`config-accepted` and the two cluster checks on `x86_64-linux` only); see [Checks and tests](#checks-and-tests). |
| `formatter` | `nixfmt-rfc-style` for `x86_64-linux` and `aarch64-linux`. |

There is no `packages` output. Every package in the catalogue is available from nixpkgs, the Arch official repositories, or the AUR, so this flake does not provide a third packaging path.

## Options

### `nixrecord` (shared) and `programs.nixrecord` (home-manager)

The shared `enable` and `package` options are declared as `nixrecord.enable` / `nixrecord.package` in `modules/nixrecord.nix`, which is imported by both the home-manager and NixOS modules. The profile, encoder and audio options are declared as `programs.nixrecord.*` in `home/nixrecord.nix` (the Home Manager convention for program modules); the home-manager module gates on the shared `nixrecord.enable`. The former `programs.nixrecord.enable` and `programs.nixrecord.package` paths still work — they warn and forward to `nixrecord.enable` / `nixrecord.package` (via `lib.mkRenamedOptionModule`).

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixrecord.enable` | `bool` | `false` | Enables profile/scene generation in the home-manager module and package installation in the NixOS module. |
| `nixrecord.package` | `package` | `pkgs.obs-studio` | OBS Studio package used by the NixOS backend. The home-manager module declares it but installs nothing. |
| `programs.nixrecord.profiles` | `attrsOf submodule` | `{ }` | Named recording profiles; each key produces a profile and a same-named scene collection. |
| `programs.nixrecord.profiles.<name>.canvas.width` | `ints.positive` | required | Base and output canvas width. |
| `programs.nixrecord.profiles.<name>.canvas.height` | `ints.positive` | required | Base and output canvas height. |
| `programs.nixrecord.profiles.<name>.fps` | `enum [ "10" "20" "24 NTSC" "25" "29.97" "30" "48" "50" "59.94" "60" ]` | `"60"` | OBS `FPSCommon` value. |
| `programs.nixrecord.profiles.<name>.codec` | `enum [ "av1" "hevc" "h264" "software" ]` | `"software"` | Encoder selection; `software` is `obs_x264`. |
| `programs.nixrecord.profiles.<name>.fallbackCodecs` | `listOf (enum [ "av1" "hevc" "h264" "software" ])` | `[ ]` | Each entry renders a complete sibling profile named `<name>-fallback-<codec>`. |
| `programs.nixrecord.profiles.<name>.rateControl` | `enum [ "CBR" "VBR" ]` | `"CBR"` | `rate_control` value in `recordEncoder.json`. |
| `programs.nixrecord.profiles.<name>.bitrate` | `ints.positive` | required | Video bitrate in Kbps; written when `rateControl` is `CBR` or `VBR`. |
| `programs.nixrecord.profiles.<name>.keyframeIntervalSeconds` | `ints.positive` | `2` | `keyint_sec` in `recordEncoder.json`. |
| `programs.nixrecord.profiles.<name>.converge` | `bool` | `false` | Opt-in key-by-key converge mode: no whole-file `basic.ini`/`recordEncoder.json`; an activation step sets exactly the declared keys at activation (see Converge mode). |
| `programs.nixrecord.profiles.<name>.encoderPreset` | `nullOr str` | `null` | Raw `preset` value passed to the encoder; omitted when null. |
| `programs.nixrecord.profiles.<name>.container` | `enum [ "mkv" "mp4" "mov" "fragmented_mp4" "hybrid_mp4" ]` | `"mkv"` | `RecFormat2` container. |
| `programs.nixrecord.profiles.<name>.outputDirectory` | `nullOr str` | `null` | `RecFilePath`; omitted when null, leaving OBS's own default in effect. |
| `programs.nixrecord.profiles.<name>.audioCodec` | `enum [ "opus" "aac" ]` | `"opus"` | `RecAudioEncoder` value. |
| `programs.nixrecord.profiles.<name>.audioTrackBitrate` | `ints.positive` | `160` | Audio bitrate in Kbps; rendered as `FFABitrate` and `Track1Bitrate` in the `[AdvOut]` section of `basic.ini`. |
| `programs.nixrecord.encoder.device` | `nullOr str` | `null` | `device` in `recordEncoder.json` for hardware codecs; omitted for `software` and when null. |
| `programs.nixrecord.audio.sink` | `nullOr str` | `null` | PipeWire/PulseAudio node name pinned as `device_id` for desktop audio. When null and `followSystemDefault` is false, no desktop-audio source is rendered. |
| `programs.nixrecord.audio.micSink` | `nullOr str` | `null` | Node name pinned for microphone/input capture. When null and `followSystemDefault` is false, no microphone source is rendered. |
| `programs.nixrecord.audio.followSystemDefault` | `bool` | `false` | Renders `device_id = "default"` for both audio sources; requires at least one of `sink`/`micSink` to be set. |

### Catalogue selections

These options are declared in `modules/catalogue.nix`, which is imported by both the NixOS and system-manager backends.

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixrecord.capture` | `listOf (enum [ "obs-studio" "v4l-utils" "noise-suppression-for-voice" "obs-pipewire-audio-capture" ])` | `[ ]` | Capture engine, device tooling and capture-chain filters to install. |
| `nixrecord.control` | `listOf (enum [ "obs-cli" "deckmaster" ])` | `[ ]` | Control-surface client and daemon to install. |
| `nixrecord.edit` | `listOf (enum [ "kdenlive" "shotcut" ])` | `[ ]` | Editors to install. |
| `nixrecord.selected` | `listOf attrs` | computed, read-only, internal | Flat list of the resolved catalogue entries for all three groups. |
| `nixrecord.archPackages` | `listOf str` | computed, read-only | pacman names of selected entries that are not in the AUR. |
| `nixrecord.aurPackages` | `listOf str` | computed, read-only | pacman names of selected entries that are in the AUR. |
| `nixrecord.nixosPackages` | `listOf str` | computed, read-only | nixpkgs attribute paths of selected entries that have a mapping. |
| `nixrecord.unavailableOnNixos` | `listOf str` | computed, read-only | Arch names of selected entries with no nixpkgs mapping. Empty for the current entries. |

### `nixrecord.install` (system-manager)

| Option | Type | Default | Purpose |
|---|---|---|---|
| `nixrecord.install.enable` | `bool` | `false` | Writes the install package and VAAPI drivers into `nixarch.packages.pacman`. |
| `nixrecord.install.package` | `str` | `"obs-studio"` | Official-repository pacman package name for OBS Studio. |
| `nixrecord.install.vaapiOptionalDeps` | `listOf str` | `[ "intel-media-driver" "libva-mesa-driver" ]` | VAAPI driver packages to install alongside OBS; these are optional dependencies of `obs-studio`, so pacman does not pull them in automatically. |

### Cluster declarations

`nixidyModules.nixrecord` is built with `nixk3s.lib.mkConsumerModule`. The types, defaults and assertions for the cluster paths are defined by that nixk3s module, not in this repository; this repository supplies `namespace = "nixrecord"` and the application catalogue. The table lists the paths exercised by `examples/all/values.nix` and by the cluster checks.

| Path | Purpose | Value in the example |
|---|---|---|
| `nixrecord.clusterPlatform.namespace` | Namespace the workloads are declared into. | `"example-media"` |
| `nixrecord.clusterPlatform.project` | Project name paired with the namespace in the cluster platform settings. | `"example-media"` |
| `nixrecord.applications.<name>` | One workload declaration, keyed by a local name. | `example-podcast`, `example-showcaller` |
| `nixrecord.applications.<name>.app` | Catalogue application to render. A name not in the catalogue is a type error. | `"castopod"`, `"ontime"` |
| `nixrecord.applications.<name>.version` | Image tag. An alternative to `.image`, not a pair with it. | `"0.0.0"` |
| `nixrecord.applications.<name>.image` | Whole image reference. An alternative to `.version`. | digest-pinned castopod reference |
| `nixrecord.applications.<name>.createNamespace` | Whether this workload anchors the namespace. At most one workload may do so. | `true` |
| `nixrecord.applications.<name>.exposure` | Exposure class, rendered as a label. | `"public"`, `"nb"` |
| `nixrecord.applications.<name>.slot` | Numeric slot; two workloads may not share one. | `10`, `11` |
| `nixrecord.applications.<name>.adopt` | Renders the Application with server-side apply and server-side diff. | `true` |
| `nixrecord.applications.<name>.state.<directory>.hostPath` | Host path backing a catalogue state directory. | `/example/state/podcast-media` |
| `nixrecord.applications.<name>.state.<directory>.claim` | Claim name backing a state directory. Exactly one of `hostPath` and `claim` may be set per directory. | not set |
| `nixrecord.applications.<name>.credentials.secret` | Name of a Secret carrying the catalogue's required environment variable names, key by key. | `"example-podcast-env"` |
| `nixrecord.applications.<name>.env.<NAME>` | Extra environment values, merged with the catalogue's values. | `env.TZ = "UTC"` |
| `nixrecord.applications.<name>.probes.readiness.<field>`, `.probes.liveness.<field>` | Probe budget overrides. The catalogue fixes which probes and fields exist. | `probes.readiness.failureThreshold = 36` |
| `nixrecord.applications.<name>.resources.cpuRequest` | CPU request. | `"250m"` |
| `nixrecord.applications.<name>.resources.memoryRequest` | Memory request. | `"512Mi"` |
| `nixrecord.applications.<name>.resources.memoryLimit` | Memory limit. | `"2Gi"` |
| `nixrecord.applications.<name>.scaling` | Scaling class, rendered as a label. | `"scale-to-zero"` |
| `nixrecord.applications.<name>.wake` | Wake front for a workload that may sleep. | `"keda"` |

Hardening (capability drop, privilege escalation and root filesystem) is derived from the catalogue and rendered into the Deployment security context. The rendered result is asserted by `checks/cluster-render.nix`.

## What it renders

For every profile `<name>` and every fallback profile `<name>-fallback-<codec>`, the home-manager module writes up to three files under the XDG config directory (a converged profile writes only the scene file whole-file and converges the other two at activation — see Converge mode):

- `obs-studio/basic/profiles/<name>/basic.ini`
- `obs-studio/basic/profiles/<name>/recordEncoder.json`
- `obs-studio/basic/scenes/<name>.json`

`basic.ini` contains the canvas size for both base and output, `FPSType=0` with the selected `FPSCommon`, `RecFormat2` from `container`, `RecAudioEncoder` from `audioCodec`, `RecTracks=1`, and `FFABitrate`/`Track1Bitrate` from `audioTrackBitrate`. `RecFilePath` is written only when `outputDirectory` is set.

`recordEncoder.json` contains `rate_control`, `keyint_sec`, and `bitrate` for `CBR`/`VBR`; `preset` is added when `encoderPreset` is set, and `device` is added for non-`software` codecs when `encoder.device` is set.

The codec names map to these OBS encoder ids:

| `codec` | `RecEncoder` |
|---|---|
| `av1` | `av1_ffmpeg_vaapi_tex` |
| `hevc` | `hevc_ffmpeg_vaapi_tex` |
| `h264` | `ffmpeg_vaapi_tex` |
| `software` | `obs_x264` |

The audio codec names map as follows:

| `audioCodec` | `RecAudioEncoder` |
|---|---|
| `opus` | `ffmpeg_opus` |
| `aac` | `ffmpeg_aac` |

Each scene collection contains one scene named `Scene` with an empty item list. Audio sources are added at the top level when configured:

- `DesktopAudioDevice1` with id `pulse_output_capture` when `audio.sink` is set or `audio.followSystemDefault` is true.
- `AuxAudioDevice1` with id `pulse_input_capture` when `audio.micSink` is set or `audio.followSystemDefault` is true.
- `device_id` is the configured node name, or the literal `"default"` when `audio.followSystemDefault` is true.

If both audio names are null and `followSystemDefault` is false, no audio source is rendered. Setting `followSystemDefault` while both names are null populates a failing assertion. On the default (non-converged) path the module never writes `global.ini` or `user.ini`; a converged profile may touch `user.ini` only to select itself while no selection exists there yet (see Converge mode).

### Converge mode

OBS rewrites `basic.ini` and `recordEncoder.json` itself whenever Settings are saved, so a whole-file store symlink is clobbered by the first save. A profile with `converge = true` therefore emits no `xdg.configFile` entry for those two files; instead, at activation, a step converges exactly the declared keys in place with `crudini --ini-options=nospace --set` (the same key set whole-file rendering emits, plus `[Video] AutoRemux=false` only when `container = "hybrid_mp4"` and `[SimpleOutput] FilePath` only when `outputDirectory` is set) and merges `recordEncoder.json` with `jq '. + $declared'`, leaving every other key, comment and profile alone. The scene collection stays whole-file in both modes. Selection in `user.ini` (`[Basic] Profile`/`ProfileDir`) is set only while unset, after which OBS owns the choice; off by default.

## Catalogues

There are two separate catalogues.

`lib/nixrecord.nix` is the host catalogue used by the catalogue options above. Each entry carries an Arch package name, a nixpkgs attribute path, and whether the Arch name is in the AUR.

| Group | Entry | Arch name | nixpkgs attribute | AUR |
|---|---|---|---|---|
| `capture` | `obs-studio` | `obs-studio` | `obs-studio` | no |
| `capture` | `v4l-utils` | `v4l-utils` | `v4l-utils` | no |
| `capture` | `noise-suppression-for-voice` | `noise-suppression-for-voice` | `rnnoise-plugin` | no |
| `capture` | `obs-pipewire-audio-capture` | `obs-pipewire-audio-capture` | `obs-studio-plugins.obs-pipewire-audio-capture` | yes |
| `control` | `obs-cli` | `obs-cli` | `obs-cli` | yes |
| `control` | `deckmaster` | `deckmaster` | `deckmaster` | yes |
| `edit` | `kdenlive` | `kdenlive` | `kdePackages.kdenlive` | no |
| `edit` | `shotcut` | `shotcut` | `shotcut` | no |

On NixOS, `modules/nixos-catalogue.nix` force-evaluates each nixpkgs attribute, adds the ones that resolve to `environment.systemPackages`, and emits a warning for a stale mapping rather than failing the whole system evaluation. On Arch, `modules/catalogue.nix` exposes `archPackages` and `aurPackages`; the consumer wires them into `nixarch.packages.pacman` and `nixarch.packages.aur`.

`lib/applications.nix` is the cluster catalogue. It holds facts about the software that do not depend on a cluster:

| Application | Image repository | HTTP port | Container state directory | Idle-safe |
|---|---|---|---|---|
| `castopod` | `castopod/castopod` | `8080` | `/var/www/castopod/public/media` | no |
| `ontime` | `getontime/ontime` | `4001` | `/data` | yes |

`castopod` requires these environment variable names, which a declaration supplies through a named Secret: `CP_DATABASE_HOSTNAME`, `CP_DATABASE_NAME`, `CP_DATABASE_USERNAME`, `CP_DATABASE_PASSWORD`, `CP_BASEURL`, `CP_CACHE_HANDLER`. It has a readiness probe at `/` with `initialDelaySeconds = 20`, `periodSeconds = 10` and `failureThreshold = 18`, and no liveness probe. Its hardening is recorded as unestablished and its root filesystem as writable.

`ontime` requires no credentials and sets `NODE_ENV = "docker"`, `ONTIME_DATA = "/data/"` and `CA_TS_FALLBACK_DIR = "/data/"`. It has a readiness probe at `/` with `periodSeconds = 5` and `failureThreshold = 24`, and a liveness probe at `/` with `periodSeconds = 15` and `failureThreshold = 6`. Its capabilities are recorded as none, privilege escalation as never, and its root filesystem as read-only.

## Usage

Home-manager configuration:

```nix
{
  imports = [ inputs.nixrecord.homeManagerModules.nixrecord ];

  programs.nixrecord = {
    enable = true;

    audio.micSink = "alsa_input.usb-example-00.analog-stereo";

    profiles.interview = {
      canvas = { width = 1920; height = 1080; };
      fps = "30";
      codec = "h264";
      fallbackCodecs = [ "software" ];
      bitrate = 12000;
    };
  };
}
```

This renders a profile named `interview` plus a full sibling profile named `interview-fallback-software`, with a matching scene collection for each. The home-manager module does not install OBS; use the NixOS or system-manager output for that.

NixOS package installation and catalogue selection:

```nix
{
  imports = [ inputs.nixrecord.nixosModules.nixrecord ];

  nixrecord.enable = true;

  nixrecord = {
    capture = [ "obs-studio" "v4l-utils" ];
    control = [ "obs-cli" "deckmaster" ];
    edit = [ "kdenlive" "shotcut" ];
  };
}
```

Arch/CachyOS through the system-manager module:

```nix
{ config, ... }:
{
  imports = [ inputs.nixrecord.systemManagerModules.nixrecord ];

  nixrecord.capture = [ "obs-studio" "obs-pipewire-audio-capture" ];
  nixrecord.control = [ "obs-cli" "deckmaster" ];
  nixrecord.edit = [ "kdenlive" ];

  nixarch.packages.pacman = config.nixrecord.archPackages;
  nixarch.packages.aur = config.nixrecord.aurPackages;
}
```

`nixrecord.install.enable = true` is a separate install path: it writes `nixrecord.install.package` and `nixrecord.install.vaapiOptionalDeps` into `nixarch.packages.pacman`.

Cluster declaration:

```nix
{
  imports = [
    inputs.nixk3s.nixidyModules.apps
    inputs.nixrecord.nixidyModules.nixrecord
  ];

  nixidy.target.repository = "https://example.org/example-org/example-gitops.git";
  nixidy.target.branch = "main";

  nixrecord.clusterPlatform = {
    namespace = "example-media";
    project = "example-media";
  };

  nixrecord.applications.podcast = {
    app = "castopod";
    version = "1.0.0"; # or `image = "...@sha256:..."`, not both
    createNamespace = true;
    exposure = "public";
    slot = 10;
    state.media.hostPath = "/data/podcast-media";
    credentials.secret = "podcast-env";
    resources.cpuRequest = "250m";
    resources.memoryRequest = "512Mi";
    resources.memoryLimit = "2Gi";
  };
}
```

The module fails with an error that `nixk3s.apps` does not exist if the nixk3s apps module is not imported. A complete invented declaration for both applications is in `examples/all/values.nix`.

## Integration with the nix* family

Flake inputs:

| Input | Role |
|---|---|
| `nixpkgs` | `nixos-unstable`; supplies `pkgs` and `lib` to the checks and to the formatter. |
| `nixidy` | Builds the real nixidy environment used by the cluster checks. |
| `nixk3s` | Family repository that provides `lib.mkConsumerModule` for `nixidyModules.nixrecord` and `nixidyModules.apps` for the cluster checks. Its `nixpkgs` and `nixidy` inputs follow this flake's. |

No sibling nix* repository was found that lists nixrecord as a flake input.

`nixarch` is not a flake input. Integration is by option path: `modules/system-manager.nix` writes to `nixarch.packages.pacman`, and `modules/catalogue.nix` exposes `archPackages` and `aurPackages` for a host to pass to `nixarch.packages.pacman` and `nixarch.packages.aur`.

## Checks and tests

`checks` is defined per system for `x86_64-linux` and `aarch64-linux`. Three checks are offered only on `x86_64-linux`: `config-accepted` runs the real OBS binary (a heavy native build whose sandbox run is not offered elsewhere), and the two cluster checks need the nixidy environment, which is offered on that system.

| Check | Systems | What it verifies |
|---|---|---|
| `checks.<system>.config-rendering` | both | Evaluates `home/nixrecord.nix` with `lib.evalModules` and a minimal home-manager stub. Asserts the rendered `basic.ini` fields, the fallback sibling profiles, `recordEncoder.json` contents, the absence of video capture sources, audio pinning versus `followSystemDefault`, and the assertion for `followSystemDefault` with no audio name. |
| `checks.<system>.catalogue-resolution` | both | Evaluates `modules/catalogue.nix` with all three groups selected. Asserts that the `edit` entries resolve into `archPackages` and `nixosPackages` and not into `aurPackages`, that `capture` and `control` still resolve, and that `selected` contains every entry. |
| `checks.x86_64-linux.config-accepted` | `x86_64-linux` | Launches the real nixpkgs `obs-studio` binary headless against a rendered profile (AV1, `hybrid_mp4`, 192 audio bitrate, 1080p60) and a fixture `user.ini`. Asserts OBS logged no encoder-id or parse errors (minus the known offscreen GL noise) and re-saved `RecEncoder`, `RecFormat2=hybrid_mp4`, the canvas keys and `FFABitrate`/`Track1Bitrate` at 192 under `[AdvOut]`. Prints `obs --version` into its build log. |
| `checks.x86_64-linux.cluster-eval` | `x86_64-linux` | Builds a nixidy environment from `nixk3s.nixidyModules.apps`, the cluster module and `examples/all/values.nix`. Asserts an empty surface renders nothing, both example workloads render, catalogue ports and state paths reach the grammar, secrets are delivered key by key, probe shapes are preserved, and each guard refuses its invalid declaration. |
| `checks.x86_64-linux.cluster-render` | `x86_64-linux` | Renders the same environment into YAML and reads the manifests back with `yq-go`. Asserts ports, `Recreate` strategies, mount paths and hostPath types, image tags or digests, probe budgets, resources, the security context, environment values, ClusterIP services, labels, adoption on the Application, and that exactly one Namespace is rendered. |

The checks are run with `nix flake check` from the repository root. In CI, `.ci/ccid.toml` defines the `native`, `eval`, `list` and `all-systems` selections. The `verify` job runs `native` and `list` on pushes to `main`, on pull requests, and on manual dispatch; the `heavy` job runs `all-systems` only on manual dispatch. Both jobs run `.ci/run-cached.sh`, which invokes the ccid runner for each selected check.

## Limitations

- No video capture source option exists. `programs.nixrecord.profiles.<name>` has no `sources` or `layout` option; each generated scene collection has one scene named `Scene` whose item list is empty, plus any configured audio sources.
- `programs.nixrecord.profiles.<name>.audioTrackBitrate` renders as `FFABitrate` and `Track1Bitrate` in the `[AdvOut]` section of `basic.ini`; only track 1 is modeled, matching `RecTracks=1`.
- `checks.x86_64-linux.config-accepted` launches OBS, but in a headless sandbox with no GPU context, so OBS fails video initialisation before it creates the recording encoder: the check asserts the encoder id OBS wrote back unchanged, not that a live encoder registered. That registration was confirmed by hand in `studies/obs-config-ground-truth.md` (Method 4); `experiments/obs-headless-probe.sh` reproduces the headless round-trip procedure.
- The cluster module declares applications into the nixk3s grammar. It does not deploy them.
- Values in `examples/all/values.nix` are invented placeholders, not a deployment.

## Licence

Outbound licence is `MIT OR Apache-2.0`. See `LICENSE-MIT` and `LICENSE-APACHE`; every source file carries `SPDX-License-Identifier: MIT OR Apache-2.0`.
