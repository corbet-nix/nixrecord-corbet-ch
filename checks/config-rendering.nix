# SPDX-License-Identifier: MIT OR Apache-2.0
# Evaluates home/nixrecord.nix for real against a minimal home-manager stub, and asserts what it
# renders — the same "Nix inspecting Nix" tier nixscroll's checks/layout-outputs.nix and
# checks/startup-contract.nix are: this proves the module renders what it INTENDS, not that OBS
# agrees. It does NOT replace a real-binary acceptance check: that is
# checks/config-accepted.nix, which launches the real OBS binary against this same rendered
# output (see flake.nix's own comment on `checks` and studies/obs-config-ground-truth.md).
#
# WHY THIS FILE EXISTS AT ALL: `nix flake check` does not evaluate `homeManagerModules` — see
# nixscroll's own checks/startup-contract.nix header for the exact mechanism (unchanged here). A
# green `nix flake check` on this repo without this file would cover nothing but flake syntax.
{
  pkgs,
  lib ? pkgs.lib,
  nixrecordModule,
}:
let
  stubs = { lib, ... }: {
    options = {
      xdg.configFile = lib.mkOption {
        type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
        default = { };
      };
      # home-manager's own xdg.configHome (what converge mode expands its paths against).
      xdg.configHome = lib.mkOption {
        type = lib.types.str;
        default = "/home/example/.config";
      };
      home.packages = lib.mkOption {
        type = lib.types.listOf lib.types.anything;
        default = [ ];
      };
      home.homeDirectory = lib.mkOption {
        type = lib.types.str;
        default = "/home/example";
      };
      home.activation = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
      };
      assertions = lib.mkOption {
        type = lib.types.listOf lib.types.anything;
        default = [ ];
      };
      warnings = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };
    };
  };

  # The real home-manager `lib.hm.dag.entryAfter` returns `{ text, deps }`; the stub's
  # `lib` above carries a minimal stand-in so the converge assertions can read the activation
  # text back. Injected via `specialArgs` so the module under test sees the extended lib.
  libWithDag = lib.extend (
    _super: _self: {
      hm.dag.entryAfter = deps: text: { inherit text deps; };
    }
  );

  baseProfile = {
    canvas = {
      width = 1920;
      height = 1080;
    };
    fps = "60";
    codec = "av1";
    fallbackCodecs = [
      "hevc"
      "software"
    ];
    rateControl = "CBR";
    bitrate = 16000;
    audioTrackBitrate = 192;
  };

  evalWith =
    extraConfig:
    (lib.evalModules {
      modules = [
        stubs
        nixrecordModule
        {
          programs.nixrecord = {
            enable = true;
            profiles.archive = baseProfile;
          }
          // extraConfig;
        }
      ];
      specialArgs = {
        inherit pkgs;
        lib = libWithDag;
      };
    }).config;

  cfgOut = (evalWith { }).xdg.configFile;

  basicIni = cfgOut."obs-studio/basic/profiles/archive/basic.ini".text;
  recordEncoderJson =
    builtins.fromJSON
      cfgOut."obs-studio/basic/profiles/archive/recordEncoder.json".text;
  sceneJson = builtins.fromJSON cfgOut."obs-studio/basic/scenes/archive.json".text;

  fallbackHevcIni = cfgOut."obs-studio/basic/profiles/archive-fallback-hevc/basic.ini".text;
  fallbackSoftwareIni = cfgOut."obs-studio/basic/profiles/archive-fallback-software/basic.ini".text;

  # A second eval with a different audioTrackBitrate, proving the rendered value tracks the
  # option rather than being a constant (192 in `baseProfile` above already cannot be OBS's
  # own 160 default passing by accident; this proves changing it changes the output).
  altBitrateIni =
    (evalWith {
      profiles.archive = baseProfile // {
        audioTrackBitrate = 256;
      };
    }).xdg.configFile."obs-studio/basic/profiles/archive/basic.ini".text;

  # `hybrid_mp4` is OBS's crash-safe MP4 (remux-on-finalize) container — confirmed by a live
  # OBS round-trip (see studies/obs-config-ground-truth.md, Method 6) before admission here.
  hybridIni =
    (evalWith {
      profiles.archive = baseProfile // {
        container = "hybrid_mp4";
      };
    }).xdg.configFile."obs-studio/basic/profiles/archive/basic.ini".text;

  # ── converge mode ──────────────────────────────────────────────────────────────────────────
  # A converged profile (`converge = true`): no whole-file entries for basic.ini/
  # recordEncoder.json, an activation step converging the declared keys, and the scene stays
  # whole-file. The fixture has outputDirectory set and container hybrid_mp4, so both
  # conditional keys must appear; the negative controls below (mkv, no outputDirectory)
  # must omit both.
  convergedProfile = baseProfile // {
    converge = true;
    container = "hybrid_mp4";
    outputDirectory = "/tmp/nixrecord-check-out";
  };
  convergedCfg = evalWith { profiles.archive = convergedProfile; };
  convergedFiles = convergedCfg.xdg.configFile;
  convergedScript = convergedCfg.home.activation."nixrecordConverge-archive".text;
  convergedFallbackScript =
    convergedCfg.home.activation."nixrecordConverge-archive-fallback-hevc".text;

  noOutHybridCfg = evalWith {
    profiles.archive = baseProfile // {
      converge = true;
      container = "hybrid_mp4";
    };
  };
  noOutHybridScript = noOutHybridCfg.home.activation."nixrecordConverge-archive".text;

  mkvOutCfg = evalWith {
    profiles.archive = baseProfile // {
      converge = true;
      outputDirectory = "/tmp/nixrecord-check-out";
    };
  };
  mkvOutScript = mkvOutCfg.home.activation."nixrecordConverge-archive".text;

  # A non-converged profile in the same evaluation is unaffected.
  mixedCfg = evalWith {
    profiles.archive = convergedProfile;
    profiles.standalone = baseProfile // {
      fallbackCodecs = [ ];
    };
  };
  mixedFiles = mixedCfg.xdg.configFile;
  mixedBasicIni = mixedFiles."obs-studio/basic/profiles/standalone/basic.ini".text;

  has = haystack: needle: lib.hasInfix needle haystack;

  # The `[AdvOut]` section of a rendered `basic.ini`: the text after its header, up to the next
  # section header (or end of file). A missing `[AdvOut]` yields "" so the assertion fails
  # rather than evaluating to a stray tail.
  advOutSection =
    ini:
    let
      parts = lib.splitString "[AdvOut]" ini;
    in
    if lib.length parts < 2 then "" else lib.head (lib.splitString "\n[" (builtins.elemAt parts 1));

  # Section-scoped containment: the needle must appear inside `[AdvOut]`, not merely somewhere
  # in the file — so a `FFABitrate`/`Track1Bitrate` drift out of `[AdvOut]` fails here even
  # though an unscoped `hasInfix` over the whole `basic.ini` would still pass.
  hasInAdvOut = ini: needle: has (advOutSection ini) needle;

  scene = lib.findFirst (s: s.id == "scene") null sceneJson.sources;
  items = scene.settings.items;

  # Audio wiring — pinned sink, not "default".
  withAudio = evalWith { audio.sink = "alsa_output.pci-0000_00_1f.3.analog-stereo.monitor"; };
  audioConfigFile = withAudio.xdg.configFile."obs-studio/basic/scenes/archive.json".text;
  audioScene = builtins.fromJSON audioConfigFile;

  withDefaultAudio = evalWith {
    audio.sink = "alsa_output.pci-0000_00_1f.3.analog-stereo.monitor";
    audio.followSystemDefault = true;
  };
  defaultAudioScene =
    builtins.fromJSON
      withDefaultAudio.xdg.configFile."obs-studio/basic/scenes/archive.json".text;

  results = {
    # ── basic.ini ──────────────────────────────────────────────────────────────────────────
    "canvas resolution renders as BaseCX/BaseCY/OutputCX/OutputCY" =
      has basicIni "BaseCX=1920"
      && has basicIni "BaseCY=1080"
      && has basicIni "OutputCX=1920"
      && has basicIni "OutputCY=1080";
    "fps renders as FPSType=0 / FPSCommon" = has basicIni "FPSType=0" && has basicIni "FPSCommon=60";
    "codec resolves to the real, runtime-confirmed av1_ffmpeg_vaapi_tex encoder id" =
      has basicIni "RecEncoder=av1_ffmpeg_vaapi_tex";
    "container defaults to mkv" = has basicIni "RecFormat2=mkv";
    "container hybrid_mp4 renders RecFormat2=hybrid_mp4" = has hybridIni "RecFormat2=hybrid_mp4";
    "no RecFilePath line when outputDirectory is unset (render only what you set)" =
      !(has basicIni "RecFilePath");
    "audioTrackBitrate renders as FFABitrate/Track1Bitrate in [AdvOut] (192, not OBS's 160 default)" =
      hasInAdvOut basicIni "FFABitrate=192" && hasInAdvOut basicIni "Track1Bitrate=192";
    "audioTrackBitrate is read from the option, not hardcoded (256 renders 256)" =
      hasInAdvOut altBitrateIni "FFABitrate=256" && hasInAdvOut altBitrateIni "Track1Bitrate=256";

    # ── fallback profiles ──────────────────────────────────────────────────────────────────
    "fallbackCodecs renders one full sibling profile per entry, same canvas" =
      has fallbackHevcIni "RecEncoder=hevc_ffmpeg_vaapi_tex" && has fallbackHevcIni "BaseCX=1920";
    "the software fallback resolves to obs_x264, not a vaapi id" =
      has fallbackSoftwareIni "RecEncoder=obs_x264";
    "fallback siblings carry the same audio bitrate keys (same profile record)" =
      hasInAdvOut fallbackHevcIni "FFABitrate=192"
      && hasInAdvOut fallbackHevcIni "Track1Bitrate=192"
      && hasInAdvOut fallbackSoftwareIni "FFABitrate=192"
      && hasInAdvOut fallbackSoftwareIni "Track1Bitrate=192";

    # ── recordEncoder.json ────────────────────────────────────────────────────────────────
    "rate_control and bitrate render for CBR" =
      recordEncoderJson.rate_control == "CBR" && recordEncoderJson.bitrate == 16000;
    "no CQP/quality key invented for a mode that doesn't use one" =
      !(recordEncoderJson ? cqp) && !(recordEncoderJson ? quality);

    # ── scene collection: no video capture source exists (removed — see README's "Sources") ──
    "no video capture source is rendered: sceneJson.sources is just the Scene itself" =
      lib.length sceneJson.sources == 1;
    "the Scene's own items list is empty (nothing left to place on the canvas)" = items == [ ];

    # ── audio: pinning vs the default-sink footgun ────────────────────────────────────────
    "no audio source at all when audio.sink is unset (silence over a guess)" =
      !(sceneJson ? DesktopAudioDevice1);
    "audio.sink pins the literal device_id, never bare \"default\"" =
      audioScene.DesktopAudioDevice1.settings.device_id
      == "alsa_output.pci-0000_00_1f.3.analog-stereo.monitor";
    "followSystemDefault, when explicitly opted into, renders literal \"default\"" =
      defaultAudioScene.DesktopAudioDevice1.settings.device_id == "default";
    "the audio source uses the real pulse_output_capture id" =
      audioScene.DesktopAudioDevice1.id == "pulse_output_capture";

    # ── assertions fire for real misconfiguration ─────────────────────────────────────────
    # `config.assertions` is DATA — a list of `{assertion, message}` — not something
    # `lib.evalModules` enforces on its own; a real home-manager activation is what turns a
    # failing entry into an actual build failure (the same division of labour NixOS's own
    # `assertions` option has). The stub above deliberately does not reimplement that
    # aggregator, so this checks the data home-manager WOULD act on, not a `tryEval` around
    # rendering — rendering itself stays lazy and never forces `assertions`.
    "followSystemDefault without any sink/micSink populates a failing assertion, correctly named" =
      let
        badAssertions = (evalWith { audio.followSystemDefault = true; }).assertions;
        failing = lib.filter (a: !a.assertion) badAssertions;
      in
      lib.length failing == 1 && has (lib.head failing).message "followSystemDefault";

    # ── converge mode ──────────────────────────────────────────────────────────────────────
    "converged profile emits no xdg.configFile entry for basic.ini or recordEncoder.json" =
      !(convergedFiles ? "obs-studio/basic/profiles/archive/basic.ini")
      && !(convergedFiles ? "obs-studio/basic/profiles/archive/recordEncoder.json");
    "converged profile keeps its scene collection whole-file" =
      convergedFiles ? "obs-studio/basic/scenes/archive.json";
    "converged activation converges RecEncoder with the resolved encoder id" =
      has convergedScript "crudini --ini-options=nospace --set"
      && has convergedScript "av1_ffmpeg_vaapi_tex";
    "RecFilePath is converged iff outputDirectory is set (both directions)" =
      has convergedScript "RecFilePath" && !(has noOutHybridScript "RecFilePath");
    # Scoped to the section, not just the key name: `has script "FilePath"` also matched
    # `RecFilePath`, so a `[SimpleOutput] FilePath` that was dropped entirely still passed as
    # long as `RecFilePath` was there (and `--set <file> SimpleOutput FilePath` is the whole
    # assertion anyway, since a key drifted to another section fails the scoped form).
    "[SimpleOutput] FilePath is converged iff outputDirectory is set (both directions)" =
      has convergedScript "SimpleOutput FilePath" && !(has noOutHybridScript "SimpleOutput FilePath");
    "[Video] AutoRemux=false is converged iff container = hybrid_mp4 (both directions)" =
      has convergedScript "Video AutoRemux false" && !(has mkvOutScript "Video AutoRemux");
    "converged activation merges recordEncoder.json with jq '. + \$declared'" =
      has convergedScript "'. + \$declared'" && has convergedScript "jq -e 'type == \"object\"'";
    "converged activation carries the profile's encoder keys in the declared merge" =
      has convergedScript "\"rate_control\":\"CBR\""
      && has convergedScript "\"bitrate\":16000"
      && has convergedScript "\"keyint_sec\":2";
    "converged activation sets user.ini selection only while unset" =
      has convergedScript "crudini --get"
      && has convergedScript "if ! crudini --get"
      && has convergedScript "Basic Profile";
    "fallbackCodecs siblings of a converged profile converge under their fallback names" =
      convergedFallbackScript != null
      && has convergedFallbackScript "archive-fallback-hevc"
      && has convergedFallbackScript "hevc_ffmpeg_vaapi_tex"
      && !(convergedFiles ? "obs-studio/basic/profiles/archive-fallback-hevc/basic.ini")
      && !(convergedFiles ? "obs-studio/basic/profiles/archive-fallback-hevc/recordEncoder.json");
    "a non-converged profile in the same evaluation is unaffected (whole-file entries present, byte-identical modulo its own [General] Name)" =
      mixedFiles ? "obs-studio/basic/profiles/standalone/basic.ini"
      && mixedFiles ? "obs-studio/basic/profiles/standalone/recordEncoder.json"
      && (mixedBasicIni == builtins.replaceStrings [ "Name=archive" ] [ "Name=standalone" ] basicIni);
    "default (non-converged) evaluation registers no converge activation" =
      !((evalWith { }).home.activation ? "nixrecordConverge-archive");

    # ── non-vacuity ────────────────────────────────────────────────────────────────────────
    "rendered basic.ini is real and non-trivial" = lib.stringLength basicIni > 50;
    "rendered scene JSON is real and non-trivial" = lib.stringLength (builtins.toJSON sceneJson) > 200;
  };

  failed = lib.attrNames (lib.filterAttrs (_: passed: !passed) results);
in
# pkgs.emptyFile, not runCommand — same fixed-output-vs-per-system reasoning as nixscroll's own
# checks/startup-contract.nix: this check decides everything at EVALUATION time, and
# `--all-systems` must not turn the formality into a real cross-arch build.
if failed == [ ] then
  pkgs.emptyFile
else
  throw ''
    nixrecord: config-rendering check failed. Failing assertions:
    ${lib.concatMapStringsSep "\n" (f: "  - ${f}") failed}
  ''
