# SPDX-License-Identifier: MIT OR Apache-2.0
# home/nixrecord.nix — homeManagerModules.nixrecord: generates OBS Studio's own on-disk config
# (namespace: programs.nixrecord) instead of hand-editing it through OBS's Settings dialog. Two
# files per named profile: `~/.config/obs-studio/basic/profiles/<name>/{basic.ini,
# recordEncoder.json}` (what to encode, and how) and one matching
# `~/.config/obs-studio/basic/scenes/<name>.json` (what to composite). Those two are rendered as a
# PAIR under the same name rather than as independent axes — OBS itself couples them through
# canvas coordinate space (a scene
# item's `pos`/`bounds` are pixels in the ACTIVE PROFILE's base canvas, not scene-collection-local),
# so keeping them 1:1 here is what stops that coupling from becoming a footgun.
#
# Installs nothing. This module never touches home.packages — see README for why (mechanism vs
# platform-backend split, same doctrine as nixscroll/nixdesktop/nixremote).
#
# GROUND TRUTH, NOT GUESSED — AND `strings` ALONE WAS NOT ENOUGH. Every literal below (source
# ids, every basic.ini key, the scene-collection JSON's top-level shape, the per-item transform
# fields) was checked against a real, installed OBS Studio 32.1.2 (Arch `extra/obs-studio`)
# three ways: `strings` on the actual binaries for literal keys/ids, a live headless round-trip
# (`QT_QPA_PLATFORM=offscreen obs` against a throwaway `XDG_CONFIG_HOME`) that generated a real
# default profile+scene and accepted a hand-authored scene item back with zero parse warnings,
# AND — because the first two still got the VAAPI encoder ids wrong — actually pointing a
# headless OBS at THIS module's own rendered output and reading which `RecEncoder` it accepted.
# `strings` found `av1_vaapi`/`hevc_vaapi`/`h264_vaapi` as real literals and this file's first
# draft assumed they were the modern/preferred ids; the live run proved that wrong
# (`error: Encoder ID 'av1_vaapi' not found` — see `codecEncoderId` below and
# `studies/obs-config-ground-truth.md`'s "Method 4"). `studies/obs-config-ground-truth.md` has
# the full methodology, every command run, and — just as importantly — the specific fields this
# process did NOT confirm (an OBS-side CQP/ICQ quality key chief among them, which is why
# `rateControl` below stops at CBR/VBR rather than including a value this module could not
# verify).
#
# NOT AN OPTION PER OBS UI SETTING. OBS's Settings dialog has far more surface than is modeled
# here (network buffering, replay buffer, multiple audio tracks, stream targets, hotkeys, ...).
# This module's scope is the one job stated in this repo's README: turn a named recording
# INTENT into the two files above. Anything else goes through a scene collection or profile you
# edit by hand in OBS. By default this module only ever writes files under its own named
# profiles/scenes and never touches `global.ini`/`user.ini` (OBS's own last-used-selection and
# window-layout state — see README's "Not managed"). A profile with `converge = true` is the
# one exception: OBS rewrites `basic.ini`/`recordEncoder.json` itself on a Settings save, so a
# whole-file store symlink is clobbered by the first save. A converged profile emits no
# `xdg.configFile` entry for those two files; instead a Home Manager activation step sets
# exactly the declared keys in place and leaves every other key, comment and profile alone
# (see the `converge` option below), and may touch `user.ini` only to select the profile
# while no selection exists there yet.
{
  lib,
  config,
  pkgs,
  ...
}:
let
  # enable/package now live in the shared nixrecord.* namespace declared by
  # modules/nixrecord.nix (imported below); the Home Manager profile surface
  # (profiles/encoder/audio) stays programs.nixrecord.* — the Home Manager
  # convention for program modules. The old programs.nixrecord.enable and
  # programs.nixrecord.package paths still work via mkRenamedOptionModule in
  # modules/nixrecord.nix (they warn and forward).
  cfg = config.programs.nixrecord;
  sharedCfg = config.nixrecord;

  inherit (lib)
    mkOption
    types
    mkIf
    mkMerge
    filter
    concatStringsSep
    concatMapStringsSep
    optional
    optionals
    mapAttrsToList
    attrNames
    ;

  # ── codec / encoder id tables ────────────────────────────────────────────────────────────
  # CORRECTED BY RUNTIME EVIDENCE, NOT BY `strings` ALONE — worth stating plainly because it
  # reversed this file's own first draft. `strings` on obs-ffmpeg.so finds `av1_vaapi`,
  # `hevc_vaapi` and `h264_vaapi` as real, standalone literals, and it is reasonable (this
  # module's own first version did exactly this) to read that as "the native/preferred VAAPI
  # encoder ids, with `*_ffmpeg_vaapi_tex` as an older compat path". A live headless OBS run
  # (`experiments/obs-headless-probe.sh`'s technique, against real obs-studio 32.1.2) proved
  # that reading wrong: `RecEncoder=av1_vaapi` was rejected outright —
  # `error: Encoder ID 'av1_vaapi' not found` — while OBS's own "Loaded Modules" log for
  # `obs-ffmpeg.so` enumerated exactly `ffmpeg_vaapi_tex`, `av1_ffmpeg_vaapi_tex` and
  # `hevc_ffmpeg_vaapi_tex` as what it actually registered. Whatever `av1_vaapi` etc. name
  # inside the binary, they are NOT the `obs_encoder` ids this OBS build registers — see
  # `studies/obs-config-ground-truth.md`'s "Method 4" for the full log excerpt and reasoning.
  # This is exactly why `studies/` ranks a live round-trip above a `strings` literal: a string
  # existing in a binary proves it is spelled that way SOMEWHERE, never that it is the specific
  # thing you assumed.
  codecEncoderId = {
    av1 = "av1_ffmpeg_vaapi_tex";
    hevc = "hevc_ffmpeg_vaapi_tex";
    # Note the missing "h264" in the id itself — confirmed from the same log line
    # ("ffmpeg_vaapi_tex (FFmpeg VAAPI H.264)"), not a typo here.
    h264 = "ffmpeg_vaapi_tex";
    # `obs_x264` — OBS's built-in software x264 encoder. The one codec value that needs no GPU
    # generation caveat at all (see studies/av1-vaapi-pixel-budget.md and the `codec` option
    # below): correct on every machine, at the cost of CPU load an iGPU-VAAPI path doesn't pay.
    software = "obs_x264";
  };

  audioEncoderId = {
    # ffmpeg_opus — modern, better quality-per-bit than AAC, and MKV (this module's default
    # container) has always supported Opus natively, unlike MP4 where Opus support is a much
    # newer and less universally-deployed addition. AAC stays available for a consumer who
    # needs MP4/CDN compatibility outside this module's own default container choice.
    opus = "ffmpeg_opus";
    aac = "ffmpeg_aac";
  };

  # ── basic.ini rendering ───────────────────────────────────────────────────────────────────
  # `FPSType = 0` selects OBS's "Common FPS Values" mode (`FPSCommon` below) rather than the
  # Integer/Fraction modes (`FPSInt`/`FPSNum`+`FPSDen`) — this is the one field in this module
  # inferred from OBS's own locale-string ordering and long-standing product convention (the
  # first item in OBS's own Video Settings FPS-type combo box), NOT independently round-tripped
  # the way the scene-item schema below was. See studies/obs-config-ground-truth.md. Restricting
  # `fps` to the literal strings OBS's `FPSCommon` combo actually ships side-steps ever needing
  # to know the Integer/Fraction mode numbers at all.
  renderBasicIni =
    name: p:
    ''
      [General]
      Name=${name}

      [Video]
      BaseCX=${toString p.canvas.width}
      BaseCY=${toString p.canvas.height}
      OutputCX=${toString p.canvas.width}
      OutputCY=${toString p.canvas.height}
      FPSType=0
      FPSCommon=${p.fps}
      ColorFormat=NV12
      ColorSpace=709
      ColorRange=Partial
      ScaleType=bicubic

      [Output]
      Mode=Advanced

      [AdvOut]
      RecType=Standard
      RecFormat2=${p.container}
      RecEncoder=${codecEncoderId.${p.codec}}
      RecAudioEncoder=${audioEncoderId.${p.audioCodec}}
      RecTracks=1
      FFABitrate=${toString p.audioTrackBitrate}
      Track1Bitrate=${toString p.audioTrackBitrate}
    ''
    + lib.optionalString (p.outputDirectory != null) "RecFilePath=${p.outputDirectory}\n";

  # ── recordEncoder.json rendering ─────────────────────────────────────────────────────────
  # Keys confirmed present in obs-ffmpeg.so's own string table: rate_control, bitrate, profile,
  # level, preset, keyint_sec, device. `bf` (b-frames) and a CQP/ICQ quality-value key were NOT
  # found as literal strings in that binary and are deliberately absent here rather than guessed
  # — see the module header and studies/obs-config-ground-truth.md. `device`, when set, should be
  # a `/dev/dri/by-path/*-render` udev symlink (stable across boots and hot-plug) rather than a
  # bare `/dev/dri/renderD1XX` (probe-order-assigned, can renumber) — the same stable-vs-probe-
  # order distinction nixscroll's own README documents for DRM card paths, without pulling in a
  # flake dependency to enforce it: this module just recommends the right kind of path.
  renderRecordEncoderJson =
    p:
    builtins.toJSON (
      {
        rate_control = p.rateControl;
      }
      // (if p.rateControl == "CBR" || p.rateControl == "VBR" then { bitrate = p.bitrate; } else { })
      // {
        keyint_sec = p.keyframeIntervalSeconds;
      }
      // lib.optionalAttrs (p.encoderPreset != null) { preset = p.encoderPreset; }
      // lib.optionalAttrs (p.codec != "software" && cfg.encoder.device != null) {
        device = cfg.encoder.device;
      }
    );

  # ── scene collection rendering ───────────────────────────────────────────────────────────
  # Shape confirmed by a live OBS load/re-save round trip — see the module header. Every field
  # below appears verbatim in that captured output; the fields OBS computes and re-adds itself
  # on save (`pos_rel`, `scale_rel`, `bounds_rel`, `scale_ref`) are deliberately omitted here,
  # exactly as they were omitted from the hand-authored fixture that round-tripped cleanly.
  # A stable, UUID-SHAPED (8-4-4-4-12 hex) identity derived from the profile+source name, not a
  # real random v4 UUID — OBS itself never re-derives this value, it only stores and echoes
  # back whatever string was already in the file (confirmed by the live round-trip: OBS re-saved
  # the hand-authored fixture's `uuid`/`source_uuid` byte-for-byte unchanged), so what matters is
  # that it's unique-enough and CONSISTENT between a source's own `uuid` and every scene item's
  # `source_uuid` referencing it — which deriving both from the same `name` guarantees for free,
  # deterministically, on every rebuild (a real random UUID would churn on every eval instead).
  mkUuid =
    seed:
    let
      h = builtins.hashString "sha256" seed;
    in
    "${builtins.substring 0 8 h}-${builtins.substring 8 4 h}-${builtins.substring 12 4 h}-${builtins.substring 16 4 h}-${builtins.substring 20 12 h}";

  audioSource =
    {
      name,
      kind,
      deviceId,
    }:
    {
      prev_ver = 0;
      inherit name;
      uuid = mkUuid name;
      id = kind;
      versioned_id = kind;
      settings = {
        device_id = deviceId;
      };
      mixers = 255;
      sync = 0;
      flags = 0;
      volume = 1.0;
      balance = 0.5;
      enabled = true;
      muted = false;
      "push-to-mute" = false;
      "push-to-mute-delay" = 0;
      "push-to-talk" = false;
      "push-to-talk-delay" = 0;
      hotkeys = { };
      deinterlace_mode = 0;
      deinterlace_field_order = 0;
      monitoring_type = 0;
      private_settings = { };
    };

  renderSceneCollection =
    name: p:
    let
      # No video capture source exists yet — see README's "Sources: cameras, microphones,
      # capture cards" for what was removed (the screen/window/region types this repo does not
      # own) and why nothing has replaced them (camera/microphone-as-video/capture-card ids are
      # unconfirmed against a real OBS the way every other id in this module is). The Scene
      # still renders, empty, so a profile with only audio pinned (see `audio.sink`/`.micSink`
      # below) is still a valid, loadable OBS scene collection rather than a malformed one.
      sceneSource = {
        prev_ver = 0;
        name = "Scene";
        uuid = mkUuid "${name}-scene";
        id = "scene";
        versioned_id = "scene";
        settings = {
          id_counter = 0;
          custom_size = false;
          items = [ ];
        };
        mixers = 0;
        sync = 0;
        flags = 0;
        volume = 1.0;
        balance = 0.5;
        enabled = true;
        muted = false;
        "push-to-mute" = false;
        "push-to-mute-delay" = 0;
        "push-to-talk" = false;
        "push-to-talk-delay" = 0;
        hotkeys = { };
        deinterlace_mode = 0;
        deinterlace_field_order = 0;
        monitoring_type = 0;
        private_settings = { };
      };

      audioSinkDeviceId = if cfg.audio.followSystemDefault then "default" else cfg.audio.sink;
      audioMicDeviceId = if cfg.audio.followSystemDefault then "default" else cfg.audio.micSink;

      topLevel = {
        inherit name;
      }
      // lib.optionalAttrs (cfg.audio.sink != null || cfg.audio.followSystemDefault) {
        DesktopAudioDevice1 = audioSource {
          name = "Desktop Audio";
          kind = "pulse_output_capture";
          deviceId = audioSinkDeviceId;
        };
      }
      // lib.optionalAttrs (cfg.audio.micSink != null || cfg.audio.followSystemDefault) {
        AuxAudioDevice1 = audioSource {
          name = "Mic/Aux";
          kind = "pulse_input_capture";
          deviceId = audioMicDeviceId;
        };
      };
    in
    builtins.toJSON (
      topLevel
      // {
        sources = [ sceneSource ];
        groups = [ ];
        scene_order = [ { name = "Scene"; } ];
        current_scene = "Scene";
        current_program_scene = "Scene";
        canvases = [ ];
        current_transition = "Fade";
        transition_duration = 300;
        transitions = [ ];
        quick_transitions = [
          {
            name = "Cut";
            duration = 300;
            hotkeys = [ ];
            id = 1;
            fade_to_black = false;
          }
          {
            name = "Fade";
            duration = 300;
            hotkeys = [ ];
            id = 2;
            fade_to_black = false;
          }
        ];
        saved_projectors = [ ];
        preview_locked = false;
        scaling_enabled = false;
        scaling_level = 0;
        scaling_off_x = 0.0;
        scaling_off_y = 0.0;
        modules = {
          scripts-tool = [ ];
        };
        version = 2;
      }
    );

  # ── converge mode (per-profile `converge = true`) ──────────────────────────────────────────
  # A converged profile emits no `xdg.configFile` entry for its `basic.ini`/`recordEncoder.json`;
  # this renders the activation step that sets exactly the declared keys in place instead.
  # Key set: the same keys `renderBasicIni` emits (reused, not a second table), plus
  # `[Video] AutoRemux=false` only when `container = "hybrid_mp4"` and `[SimpleOutput] FilePath`
  # (same value as `RecFilePath`) only when `outputDirectory` is set — both follow the server
  # copy's mapping, the "render only what you set" rule applied unchanged. `recordEncoder.json`
  # is merged with `jq '. + $declared'` over exactly `renderRecordEncoderJson`'s keys for the
  # profile. The paths are expanded here against `config.home.homeDirectory` (the home-manager
  # default `xdg.configFile` targets); seeding `${XDG_CONFIG_HOME}` differently than
  # `${homeDirectory}/.config` is a proof-scratch concern, handled in the proof by substituting
  # the home directory before running the same script text.
  esc = lib.escapeShellArg;

  convergeKeys =
    name: p:
    (
      [
        [
          "General"
          "Name"
          name
        ]
        [
          "Video"
          "BaseCX"
          (toString p.canvas.width)
        ]
        [
          "Video"
          "BaseCY"
          (toString p.canvas.height)
        ]
        [
          "Video"
          "OutputCX"
          (toString p.canvas.width)
        ]
        [
          "Video"
          "OutputCY"
          (toString p.canvas.height)
        ]
        [
          "Video"
          "FPSType"
          "0"
        ]
        [
          "Video"
          "FPSCommon"
          p.fps
        ]
        [
          "Video"
          "ColorFormat"
          "NV12"
        ]
        [
          "Video"
          "ColorSpace"
          "709"
        ]
        [
          "Video"
          "ColorRange"
          "Partial"
        ]
        [
          "Video"
          "ScaleType"
          "bicubic"
        ]
        [
          "Output"
          "Mode"
          "Advanced"
        ]
        [
          "AdvOut"
          "RecType"
          "Standard"
        ]
        [
          "AdvOut"
          "RecFormat2"
          p.container
        ]
        [
          "AdvOut"
          "RecEncoder"
          codecEncoderId.${p.codec}
        ]
        [
          "AdvOut"
          "RecAudioEncoder"
          audioEncoderId.${p.audioCodec}
        ]
        [
          "AdvOut"
          "RecTracks"
          "1"
        ]
        [
          "AdvOut"
          "FFABitrate"
          (toString p.audioTrackBitrate)
        ]
        [
          "AdvOut"
          "Track1Bitrate"
          (toString p.audioTrackBitrate)
        ]
      ]
      ++ lib.optional (p.container == "hybrid_mp4") [
        "Video"
        "AutoRemux"
        "false"
      ]
      ++ lib.optionals (p.outputDirectory != null) [
        [
          "AdvOut"
          "RecFilePath"
          p.outputDirectory
        ]
        [
          "SimpleOutput"
          "FilePath"
          p.outputDirectory
        ]
      ]
    );

  # The declared `recordEncoder.json` keys for one profile — the same key set
  # `renderRecordEncoderJson` emits (rate_control, bitrate for CBR/VBR, keyint_sec, and
  # preset/device when set), derived directly from the profile record so a fallback sibling's
  # resolved codec is honoured. Read back through a `toJSON`/`fromJSON` round-trip so the
  # merged override object is exactly what whole-file rendering would write.
  renderRecordEncoderOverrides =
    p:
    builtins.fromJSON (
      builtins.toJSON (
        {
          rate_control = p.rateControl;
        }
        // (if p.rateControl == "CBR" || p.rateControl == "VBR" then { bitrate = p.bitrate; } else { })
        // {
          keyint_sec = p.keyframeIntervalSeconds;
        }
        // lib.optionalAttrs (p.encoderPreset != null) { preset = p.encoderPreset; }
        // lib.optionalAttrs (p.codec != "software" && cfg.encoder.device != null) {
          device = cfg.encoder.device;
        }
      )
    );

  # The activation body for one converged profile, as plain script text (so a check can read
  # back exactly what will run). Wrapped in a subshell so its `set -eu` and PATH export stay
  # inside this entry and never leak into neighbouring activation entries.
  renderConvergeScript =
    name: p:
    let
      base = "${config.home.homeDirectory}/.config/obs-studio";
      userIni = "${base}/user.ini";
      profileDir = "${base}/basic/profiles/${name}";
      basicIni = "${profileDir}/basic.ini";
      encoderJson = "${profileDir}/recordEncoder.json";
    in
    ''
      (
      set -eu
      export PATH=${
        lib.makeBinPath [
          pkgs.crudini
          pkgs.coreutils
          pkgs.util-linux
          pkgs.jq
        ]
      }
      install -d -m 0755 ${esc profileDir}
      if [ -e ${esc userIni} ]; then
        crudini --del ${esc userIni} General Profile 2>/dev/null || true
        crudini --del ${esc userIni} General ProfileDir 2>/dev/null || true
      fi
      if ! crudini --get ${esc userIni} Basic Profile > /dev/null 2>&1; then
        crudini --ini-options=nospace --set ${esc userIni} Basic Profile ${esc name}
        crudini --ini-options=nospace --set ${esc userIni} Basic ProfileDir ${esc name}
      fi
      ${lib.concatMapStringsSep "\n" (
        k:
        "crudini --ini-options=nospace --set ${esc basicIni} ${esc (builtins.elemAt k 0)} ${esc (builtins.elemAt k 1)} ${esc (builtins.elemAt k 2)}"
      ) (convergeKeys name p)}
      enc=${esc encoderJson}
      current=$(cat "$enc" 2>/dev/null) && printf '%s' "$current" | jq -e 'type == "object"' > /dev/null 2>&1 || current='{}'
      printf '%s' "$current" | jq --argjson declared ${esc (builtins.toJSON (renderRecordEncoderOverrides p))} '. + $declared' > "$enc.new"
      mv -f "$enc.new" "$enc"
      )
    '';

  fpsCommonValues = [
    "10"
    "20"
    "24 NTSC"
    "25"
    "29.97"
    "30"
    "48"
    "50"
    "59.94"
    "60"
  ];

  # NO `sourceType`/`layoutType` HERE, DELIBERATELY. This module used to render a video capture
  # source as `output` / `window` / `region` — OBS's own `pipewire-screen-capture-source` /
  # `pipewire-window-capture-source` — which is screen/window capture, out of this repo's scope
  # per README's placement rule (that belongs to whatever repo owns the display surface:
  # nixremote/nixdesktop/nixscroll). Those were the ONLY source types this module ever
  # implemented, so removing them removes the whole mechanism, not one enum value among several.
  # See README's "Sources: cameras, microphones, capture cards" for what a consumer relying on
  # the old types needs to do instead, and Status item 1 for why a camera/mic/capture-card
  # replacement isn't a drop-in: no id for one has cleared this repo's own confirmation bar yet.

  profileType = types.submodule {
    options = {
      canvas = {
        width = mkOption {
          type = types.ints.positive;
          example = 1920;
          description = "Base AND output canvas width — this module does not model a separate downscale between the two (see README's Status/left-out-of-v1).";
        };
        height = mkOption {
          type = types.ints.positive;
          example = 1080;
          description = "Base AND output canvas height.";
        };
      };

      fps = mkOption {
        type = types.enum fpsCommonValues;
        default = "60";
        description = ''
          One of OBS's own `FPSCommon` values (`${concatStringsSep ", " fpsCommonValues}`) — a
          closed, real set rather than an arbitrary integer, chosen so this module never has to
          resolve which FPSType mode number pairs with FPSInt/FPSNum+FPSDen (see the header
          comment on `FPSType` above). Ordinary integer frame rates that AREN'T in this list
          (e.g. 90, 120) are a real OBS capability this module does not expose in v1.
        '';
      };

      codec = mkOption {
        type = types.enum (attrNames codecEncoderId);
        default = "software";
        description = ''
          `software` (OBS's `obs_x264`) is the only value guaranteed correct on any machine —
          the reason it is the default, not a recommendation to actually use it for real
          recording. AV1/HEVC/H264 hardware encode is GENERATION-DEPENDENT, not merely
          vendor-dependent: AMD RDNA2 has AV1 *decode* but not *encode* (arrived with RDNA3);
          Intel needs Arc/Xe or roughly 11th-gen-Core-or-newer Quick Sync for AV1 encode. This
          module cannot detect that for you (declared, never probed — the same doctrine
          nixarch's own `distro` option documents: evaluation happens wherever the flake is
          built, not necessarily on the target machine, so an eval-time hardware probe would as
          often as not answer for the WRONG box). Get this wrong and OBS itself refuses to start
          the recording with a real, loud error — not a silent failure — but see `fallbackCodecs`
          below for not discovering that mid-capture.
        '';
      };

      fallbackCodecs = mkOption {
        type = types.listOf (types.enum (attrNames codecEncoderId));
        default = [ ];
        example = [
          "hevc"
          "software"
        ];
        description = ''
          Renders one COMPLETE SIBLING PROFILE per entry — named `<profile>-fallback-<codec>`,
          identical in every other setting — rather than an automatic runtime chain. OBS's own
          profile file format names exactly one `RecEncoder`; there is no config-level "try A,
          then B" primitive to render even if this module wanted one. What Nix CAN do, and what
          this renders, is make every fallback a real, already-configured, one-click-away OBS
          profile instead of something to hand-type while a recording is already failing —
          worth doing given `studies/av1-vaapi-pixel-budget.md`'s own point that a dropped frame
          in a live capture is unrecoverable, unlike a batch encode that can simply run slower.
        '';
      };

      rateControl = mkOption {
        type = types.enum [
          "CBR"
          "VBR"
        ];
        default = "CBR";
        description = ''
          `rate_control` in the rendered `recordEncoder.json`. CBR (the default) gives a
          predictable file-size-per-minute, which is usually what you want for a recording tool
          rather than a stream. CQP/ICQ (bounded-quality, unbounded size) are real modes OBS's
          VAAPI encoders support but are NOT modeled here — this module could not confirm the
          settings-dict key that carries their quality value against the real binary's own
          string table (`rate_control`/`bitrate`/`profile`/`level`/`preset`/`keyint_sec` all
          confirmed; a CQP/ICQ value key did not turn up the same way — see
          studies/obs-config-ground-truth.md). Left out rather than guessed.
        '';
      };

      bitrate = mkOption {
        type = types.ints.positive;
        example = 20000;
        description = ''
          Kbps. NO DEFAULT — the right value depends on resolution, codec and content in a way
          no single number is correct across profiles (see README's "no invented numbers"). As
          a starting point to tune from, not a measured fact: AV1/HEVC at 1080p60 archive
          quality is commonly quoted around 12000-20000; scale roughly with pixel count for
          other resolutions, and roughly halve it (AV1 vs H264) or by a smaller factor (HEVC vs
          H264) for the same perceptual quality.
        '';
      };

      keyframeIntervalSeconds = mkOption {
        type = types.ints.positive;
        default = 2;
        description = "`keyint_sec` in the rendered recordEncoder.json. 2s is OBS's own long-standing default.";
      };

      converge = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Opt-in per-profile converge mode (default off; whole-file rendering unchanged when
          off). OBS rewrites `basic.ini`/`recordEncoder.json` itself whenever Settings are
          saved, so a whole-file store symlink is clobbered by the first save. With this on,
          the profile emits NO `xdg.configFile` entry for its `basic.ini`/`recordEncoder.json`
          (the scene collection stays whole-file in both modes); instead a Home Manager
          activation step converges exactly the declared keys at activation and leaves every
          other key, comment and profile alone: `basic.ini` key by key with
          `crudini --ini-options=nospace --set` for the same key set `renderBasicIni` emits,
          plus `[Video] AutoRemux=false` only when `container = "hybrid_mp4"` and
          `[SimpleOutput] FilePath` (same value, only when `outputDirectory` is set); and
          `recordEncoder.json` by merging the declared keys into the current file with
          `jq '. + $declared'`. Profile selection: set `[Basic] Profile`/`ProfileDir` in
          `user.ini` only while unset (and delete the stale `[General]` copies OBS never
          reads) — after that OBS owns the selection and a menu switch is never undone.
        '';
      };

      encoderPreset = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "balanced";
        description = ''
          Raw passthrough to the encoder's own `preset` key. Deliberately not an enum: VAAPI
          preset names are driver-dependent (Intel's media-driver and Mesa's gallium VAAPI
          driver do not necessarily expose the same preset vocabulary), and modeling one finite
          set here risks being wrong for a real device the same way `rateControl`'s dropped
          CQP/ICQ key would have been if guessed — same "write raw, no natural finite option
          tree" reasoning nixscroll uses for scroll's animation-curve grammar.
        '';
      };

      container = mkOption {
        type = types.enum [
          "mkv"
          "mp4"
          "mov"
          "fragmented_mp4"
          "hybrid_mp4"
        ];
        default = "mkv";
        description = ''
          `RecFormat2`. `mkv` is OBS's own long-standing recommendation for recording
          specifically (crash-safe and resumable — a `.mkv` from a killed process still plays;
          an interrupted `.mp4` frequently does not) and this module's default for the same
          reason. Remux to mp4/mov after the fact if you need it for editing-software
          compatibility; OBS ships a "Remux" tool for exactly that. `hybrid_mp4` is OBS's
          crash-safe MP4 (remux-on-finalize) container, confirmed by round-trip.
        '';
      };

      outputDirectory = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "/home/me/Videos/nixrecord";
        description = ''
          `RecFilePath`. `null` (the default) omits the key and leaves OBS's own default
          (typically `~/Videos`) in effect — "render only what you set", same as nixscroll's
          `outputs`.
        '';
      };

      audioCodec = mkOption {
        type = types.enum (attrNames audioEncoderId);
        default = "opus";
        description = "`RecAudioEncoder`. See the `audioEncoderId` comment above for why Opus is the default.";
      };

      audioTrackBitrate = mkOption {
        type = types.ints.positive;
        default = 160;
        description = ''
          Kbps for the recorded audio track, rendered as `FFABitrate` and `Track1Bitrate` in the
          `[AdvOut]` section of `basic.ini` (both at this value — OBS writes the pair together, and
          `RecTracks=1` means track 1 is the recorded track). 160 is a reasonable, commonly-used
          default for either codec at this default. OBS only honours its offered bitrate steps
          (160 default; e.g. 192/256/288) and resets other values on load — a live round-trip
          showed invalid steps such as 111/222/333/444 do not survive a load/re-save (study
          Method 5) — so pick a step OBS offers.
        '';
      };

      # NO `sources`/`layout` HERE — see the comment above `profileType` for why: this module has
      # no video capture source type left to place, having removed the only ones it ever
      # implemented (screen/window/region — out of scope) with no confirmed replacement yet. A
      # profile today renders encode settings and, if `audio.sink`/`.micSink` are set, an
      # audio-only scene.
    };
  };
in
{
  imports = [ ../modules/nixrecord.nix ];

  options.programs.nixrecord = {
    profiles = mkOption {
      type = types.attrsOf profileType;
      default = { };
      description = ''
        Named recording intents. Each key becomes an OBS profile directory AND a same-named
        scene collection — see the module header for why the two are paired rather than
        independent. Empty by default; a consumer names their own profiles (`archive`,
        `screencast`, `quick`, ...), there is no house default profile shipped here (this
        module has no idea what resolution or bitrate is right for someone else's machine —
        same "mechanism public, values private" doctrine as every repo in this family).
      '';
    };

    encoder.device = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "/dev/dri/by-path/pci-0000:00:02.0-render";
      description = ''
        `device` in every hardware-encoded profile's recordEncoder.json (omitted for
        `codec = "software"` profiles, and when this is left null). `null`, the default, lets
        VAAPI auto-select — correct on a single-iGPU laptop, which covers most of this module's
        intended audience. On a multi-GPU box, point this at a `/dev/dri/by-path/*-render`
        symlink (udev's own stable-across-boots identity for a render node), never a bare
        `/dev/dri/renderD1XX` — that name is assigned in PROBE ORDER and can renumber on a
        kernel/driver update, silently pointing this at the wrong GPU after a reboot.
      '';
    };

    audio = {
      sink = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "alsa_output.pci-0000_00_1f.3.analog-stereo.monitor";
        description = ''
          The exact PipeWire/PulseAudio node name (`pactl list short sinks`, or that sink's own
          `.monitor` source for desktop-audio capture) to pin as `device_id` for every profile's
          `DesktopAudioDevice1`. `null`, the default, means no desktop-audio source is rendered
          into any scene collection at all — silence over a guess.

          READ THIS BEFORE SETTING `followSystemDefault` INSTEAD. `device_id = "default"`
          (what OBS itself falls back to, and what `followSystemDefault` below opts back into)
          means "whatever PipeWire's policy daemon currently calls the default sink" —
          re-evaluated on EVERY device event, not fixed at recording start. That is a real
          failure mode, not a hypothetical one: a policy daemon re-elects the default sink when
          any device appears or disappears, and on a machine that also mirrors audio from
          another host over a network audio fabric (a sink that "appears" over the network, not
          plugged in locally), that re-election can point a live recording's captured audio at a
          sink physically producing sound on a DIFFERENT machine — silently, mid-recording, with
          the level meters still moving because SOMETHING is still being captured, just not what
          you meant. This has actually happened, on a real streaming host in this project's own
          reference estate. Pinning the exact node name here is the fix: PipeWire's policy
          re-election can only ever change what "default" MEANS, never what a literal node name
          resolves to.
        '';
      };

      micSink = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "alsa_input.usb-Corsair_HS80-00.mono-fallback";
        description = "Same pinning, for `AuxAudioDevice1` (microphone/input capture). `null` renders no mic source.";
      };

      followSystemDefault = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Escape hatch: renders `device_id = "default"` instead of `sink`/`micSink`, restoring
          the exact re-election failure mode `sink`'s own description warns about. Off by
          default — this module does not silently fall back to "default" just because `sink`
          was left null; it renders no audio source at all in that case (see `sink` above).
          Turn this on only with a specific, considered reason (a single-purpose recording box
          with genuinely no other audio devices ever attached, say); it is not the "just make it
          work" setting.
        '';
      };
    };
  };

  config = mkIf sharedCfg.enable (
    let
      profileNames = attrNames cfg.profiles;

      # Expands each declared profile into itself plus one sibling per `fallbackCodecs` entry —
      # see that option's own description for why this is real sibling profiles and not a
      # runtime chain.
      expandedProfiles = lib.concatMap (
        name:
        let
          p = cfg.profiles.${name};
        in
        [
          {
            inherit name;
            profile = p;
          }
        ]
        ++ map (fc: {
          name = "${name}-fallback-${fc}";
          profile = p // {
            codec = fc;
            fallbackCodecs = [ ];
          };
        }) p.fallbackCodecs
      ) profileNames;
    in
    {
      # A converged profile emits no `xdg.configFile` entry for its
      # `basic.ini`/`recordEncoder.json` — the activation entries below converge them key by
      # key instead, so the two mechanisms can never fight over one file. The scene
      # collection stays whole-file in both modes.
      xdg.configFile = lib.listToAttrs (
        lib.concatMap (
          { name, profile }:
          [
            {
              name = "obs-studio/basic/scenes/${name}.json";
              value.text = renderSceneCollection name profile;
            }
          ]
          ++ lib.optionals (!profile.converge) [
            {
              name = "obs-studio/basic/profiles/${name}/basic.ini";
              value.text = renderBasicIni name profile;
            }
            {
              name = "obs-studio/basic/profiles/${name}/recordEncoder.json";
              value.text = renderRecordEncoderJson profile;
            }
          ]
        ) expandedProfiles
      );

      # One activation entry per converged profile (fallbacks included, under their
      # `<name>-fallback-<codec>` names); `{}` when no profile converges.
      home.activation = lib.listToAttrs (
        lib.concatMap (
          { name, profile }:
          lib.optional profile.converge {
            name = "nixrecordConverge-${name}";
            value = lib.hm.dag.entryAfter [ "writeBoundary" ] (renderConvergeScript name profile);
          }
        ) expandedProfiles
      );

      assertions = [
        {
          assertion = cfg.audio.sink != null || cfg.audio.micSink != null || !cfg.audio.followSystemDefault;
          message = "programs.nixrecord.audio.followSystemDefault is set but neither `sink` nor `micSink` is — there is no audio source for it to affect. Set at least one, or drop followSystemDefault.";
        }
      ];
    }
  );
}
