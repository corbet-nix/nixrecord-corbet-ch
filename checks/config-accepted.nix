# SPDX-License-Identifier: MIT OR Apache-2.0
# Real-OBS acceptance check: renders a representative profile through
# home/nixrecord.nix, drops it into a throwaway XDG_CONFIG_HOME, launches the real
# nixpkgs `obs-studio` binary against it, and reads back what OBS accepted and re-saved.
# This is the check nixscroll's own checks/config-accepted.nix is for scroll: the tier
# ABOVE checks/config-rendering.nix, which proves what the module INTENDS to render.
#
# WHAT IT ASSERTS, AND WHY EACH ONE IS A REAL SIGNAL RATHER THAN A GREP THAT ALWAYS PASSES:
#  - OBS LOADED the seeded profile and scene collection: its re-saved basic.ini still
#    carries the rendered keys. OBS's ini writer preserves unknown keys (study Method 5),
#    so preservation alone is not proof of a read; the keys checked here are ones OBS
#    itself owns and writes, so a value it did not accept would be reset to its default
#    (FFABitrate/Track1Bitrate back to 160, RecFormat2 to its own default) rather than kept.
#  - The encoder-id / parse-error scan over OBS's log excludes the known offscreen
#    GL/swapchain noise exactly as experiments/obs-headless-probe.sh does.
#
# WHAT IT CANNOT ASSERT IN A HEADLESS SANDBOX, STATED RATHER THAN HIDDEN: with no GPU
# context, OBS may fail video initialisation before it ever creates the recording encoder,
# so a wrong RecEncoder id may not produce its `Encoder ID ... not found` line here. The
# encoder id is therefore ALSO asserted as the string OBS wrote back unchanged (a wrong
# id seeded in a scratch copy fails that comparison even when no live encoder is created);
# the live registration was confirmed by hand in studies/obs-config-ground-truth.md
# Method 4. The check does NOT claim more than that.
#
# VERSION RECORDING: `obs --version` is printed into the build log. The study's Methods
# 1-4 used OBS 32.1.2 while Methods 5-6 and this check run nixpkgs OBS (33.0.3 at the
# time of writing) -- the log states which binary ran so that gap stays visible.
{
  pkgs,
  lib ? pkgs.lib,
  nixrecordModule,
}:
let
  # The same minimal home-manager stub checks/config-rendering.nix uses -- one stub
  # design for this repo, not a second fork of it.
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
      # Declared (empty by default) so the module's converge activation definitions resolve
      # against this stub exactly as they do against real home-manager; an option path with
      # no declaration errors even when its definition is empty or conditioned off.
      home.activation = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        default = { };
      };
      home.homeDirectory = lib.mkOption {
        type = lib.types.str;
        default = "/home/example";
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

  profileName = "archive";

  # A representative profile: hardware AV1, hybrid_mp4 (slice 01's container value --
  # this check is also its live-binary acceptance), non-default 192 audio bitrate,
  # 1080p60 at 16000 Kbps.
  profile = {
    canvas = {
      width = 1920;
      height = 1080;
    };
    fps = "60";
    codec = "av1";
    rateControl = "CBR";
    bitrate = 16000;
    audioTrackBitrate = 192;
    container = "hybrid_mp4";
  };

  cfg =
    (lib.evalModules {
      modules = [
        stubs
        nixrecordModule
        {
          programs.nixrecord = {
            enable = true;
            profiles.${profileName} = profile;
          };
        }
      ];
      specialArgs = { inherit pkgs; };
    }).config;

  configFile = cfg.xdg.configFile;
  basicIniPath = "obs-studio/basic/profiles/${profileName}/basic.ini";
  encoderJsonPath = "obs-studio/basic/profiles/${profileName}/recordEncoder.json";
  sceneJsonPath = "obs-studio/basic/scenes/${profileName}.json";

  # The fixture user.ini [Basic] stanza that points OBS at the profile/scene by name --
  # the throwaway-XDG_CONFIG_HOME arrangement of the study's Method 4. global.ini and
  # user.ini stay unmanaged by the module; this one is check scaffolding, written inside
  # the scratch tree only, never rendered by the module.
  userIni = ''
    [Basic]
    Profile=${profileName}
    ProfileDir=${profileName}
    SceneCollection=${profileName}
    SceneCollectionFile=${profileName}
  '';

  # Materialise the rendered texts as store files to copy from. The rendered
  # `.text` is file CONTENT, not a path — `cp <text>` can never have worked.
  renderedBasicIni = pkgs.writeText "basic.ini" configFile.${basicIniPath}.text;
  renderedEncoderJson = pkgs.writeText "recordEncoder.json" configFile.${encoderJsonPath}.text;
  renderedSceneJson = pkgs.writeText "${profileName}.json" configFile.${sceneJsonPath}.text;
  renderedUserIni = pkgs.writeText "user.ini" userIni;

  # Copy only the main profile (not the fallback siblings) and its matching scene.
  # `install -m 0644` rather than `cp`: the files MUST be writable, or OBS cannot re-save
  # them and the assertions below would read back the untouched seeded bytes (see the
  # `assertions` comment on why that would make every check pass vacuously).
  seed = ''
    mkdir -p "$XDG_CONFIG_HOME/obs-studio/basic/profiles/${profileName}" \
             "$XDG_CONFIG_HOME/obs-studio/basic/scenes"
    install -m 0644 ${renderedBasicIni} "$XDG_CONFIG_HOME/obs-studio/basic/profiles/${profileName}/basic.ini"
    install -m 0644 ${renderedEncoderJson} "$XDG_CONFIG_HOME/obs-studio/basic/profiles/${profileName}/recordEncoder.json"
    install -m 0644 ${renderedSceneJson} "$XDG_CONFIG_HOME/obs-studio/basic/scenes/${profileName}.json"
    install -m 0644 ${renderedUserIni} "$XDG_CONFIG_HOME/obs-studio/user.ini"
  '';

  savedBasicIni = "xdgconfig/obs-studio/basic/profiles/${profileName}/basic.ini";
  obsLog = "obs.log";
  expectedEncoder = "av1_ffmpeg_vaapi_tex";

  # Assertions evaluated inside the build, after OBS has run. Section-scoped for
  # [AdvOut] like checks/config-rendering.nix: a key drifted out of [AdvOut] fails.
  #
  # WHY THESE ARE NOT VACUOUS: the profile files are seeded, so `[ ! -f ... ]` alone could
  # never fail, and OBS's ini writer preserves unknown keys (study Method 5), so reading a key
  # back unchanged proves nothing by itself if OBS never loaded the profile. Two things make
  # the read-back a real signal: (1) the seeded files are writable, so OBS's own re-save
  # actually rewrites them; (2) OBS ADDS keys it owns (RecAudioEncoder, RecTracks,
  # RecFormat2's [SimpleOutput] twin, ...) on load/save, so the `OBS wrote` marker below is
  # absent from the rendered file and present only if OBS really loaded and re-saved it. The
  # values checked are ones OBS resets to its own defaults when it does not accept them.
  assertions = ''
    obsWroteMarker=RecAudioEncoder
    if [ ! -f ${savedBasicIni} ]; then echo "FAIL: OBS never re-saved ${savedBasicIni}"; exit 1; fi
    if cmp -s ${renderedBasicIni} ${savedBasicIni}; then
      echo "FAIL: ${savedBasicIni} is byte-identical to the seeded file -- OBS did not re-save it"
      exit 1
    fi
    if ! grep -q "^$obsWroteMarker=" ${savedBasicIni}; then
      echo "FAIL: OBS-written key $obsWroteMarker missing -- OBS did not load/re-save the profile"
      exit 1
    fi
    saved=$(cat ${savedBasicIni})
    fail=0
    check() { # name expected actual
      if [ "$2" = "$3" ]; then echo "ok: $1 = $3"; else echo "FAIL: $1 expected '$2' got '$3'"; fail=1; fi
    }
    check RecEncoder ${expectedEncoder} "$(sed -n 's/^RecEncoder=//p' <<<"$saved" | head -n1)"
    check RecFormat2 hybrid_mp4 "$(sed -n '/^\[AdvOut\]/,/^\[/p' <<<"$saved" | sed -n 's/^RecFormat2=//p' | head -n1)"
    check BaseCX 1920 "$(sed -n 's/^BaseCX=//p' <<<"$saved" | head -n1)"
    check BaseCY 1080 "$(sed -n 's/^BaseCY=//p' <<<"$saved" | head -n1)"
    check OutputCX 1920 "$(sed -n 's/^OutputCX=//p' <<<"$saved" | head -n1)"
    check OutputCY 1080 "$(sed -n 's/^OutputCY=//p' <<<"$saved" | head -n1)"
    advout=$(sed -n '/^\[AdvOut\]/,/^\[/p' <<<"$saved")
    check "AdvOut FFABitrate" 192 "$(sed -n 's/^FFABitrate=//p' <<<"$advout" | head -n1)"
    check "AdvOut Track1Bitrate" 192 "$(sed -n 's/^Track1Bitrate=//p' <<<"$advout" | head -n1)"
    # Scene JSON: OBS re-saved it and kept our scene. Presence-and-value, not
    # byte identity (OBS re-indents and adds bookkeeping fields).
    if grep -qE '"id"[[:space:]]*:[[:space:]]*"scene"' "$XDG_CONFIG_HOME/obs-studio/basic/scenes/${profileName}.json" \
       && grep -qE '"name"[[:space:]]*:[[:space:]]*"Scene"' "$XDG_CONFIG_HOME/obs-studio/basic/scenes/${profileName}.json"; then
      echo "ok: scene JSON kept the Scene source"
    else echo "FAIL: scene JSON lost the Scene source"; fail=1; fi
    # The log scan, per the brief: encoder-id / parse / unknown-key errors,
    # minus the known offscreen GL noise exactly as the probe script filters.
    bad=$(grep -iE "error: Encoder ID|error:.*not found|failed to load|parse error|unknown key|invalid.*(encoder|format)" ${obsLog} \
          | grep -viE 'swap chain|gl_platform|geometry|sentinel|propagateSize|decklink|nvenc|nvidia' || true)
    if [ -n "$bad" ]; then echo "FAIL: OBS log reported encoder/parse errors:"; echo "$bad"; fail=1; else echo "ok: no encoder/parse errors in OBS log"; fi
    [ "$fail" -eq 0 ] || { echo "config-accepted: FAILED"; exit 1; }
    echo "config-accepted: PASSED"
  '';

in
pkgs.runCommand "config-accepted"
  {
    nativeBuildInputs = [
      pkgs.obs-studio
      pkgs.xvfb-run
    ];
    env = {
      HOME = "$TMPDIR/home";
      XDG_CONFIG_HOME = "$TMPDIR/xdgconfig";
      XDG_CACHE_HOME = "$TMPDIR/xdgcache";
      XDG_DATA_HOME = "$TMPDIR/xdgdata";
    };
  }
  ''
    export HOME=$TMPDIR/home XDG_CONFIG_HOME=$TMPDIR/xdgconfig XDG_CACHE_HOME=$TMPDIR/xdgcache XDG_DATA_HOME=$TMPDIR/xdgdata
    mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME"
    cd $TMPDIR
    ${seed}
    echo "== seeded files =="
    find "$XDG_CONFIG_HOME" -type f | sort

    { echo "== obs --version =="; obs --version || true; echo; } | tee ${obsLog}
    echo "== launching OBS headless under xvfb ==" | tee -a ${obsLog}
    # The study's Method 5/6 launch: xvfb-run, explicit profile/collection,
    # --multi; timeout kill expected (headless OBS never exits alone). QT
    # offscreen underneath avoids a real display dependency in the sandbox.
    QT_QPA_PLATFORM=offscreen XDG_CONFIG_HOME="$XDG_CONFIG_HOME" XDG_CACHE_HOME="$XDG_CACHE_HOME" \
      XDG_DATA_HOME="$XDG_DATA_HOME" \
      timeout 20 xvfb-run -a obs --disable-shutdown-check --minimize-to-tray \
        --profile ${profileName} --collection ${profileName} --multi \
      >>${obsLog} 2>&1 || true

    echo "== OBS log (filtered) =="
    grep -iE 'error|warn|unknown|invalid|reject|not found|encoder|version' ${obsLog} \
      | grep -viE 'swap chain|gl_platform|geometry|sentinel|propagateSize|decklink|nvenc|nvidia' || true
    echo "== re-saved basic.ini =="
    cat ${savedBasicIni} 2>/dev/null || echo "(missing: OBS did not re-save basic.ini)"
    echo "== re-saved scene JSON (head) =="
    head -n 40 "$XDG_CONFIG_HOME/obs-studio/basic/scenes/${profileName}.json" 2>/dev/null || echo "(missing)"

    ${assertions}
    touch $out
  ''
