# SPDX-License-Identifier: MIT OR Apache-2.0
# Shared option surface for nixrecord's system side (namespace: nixrecord).
# Imported by both the NixOS module (modules/nixos.nix) and the Home Manager
# module (home/nixrecord.nix). The profile/encoder/audio options stay in the
# Home Manager namespace (programs.nixrecord.* in home/nixrecord.nix); only
# `enable` and `package` live here, beside the catalogue selections
# (modules/catalogue.nix) and nixrecord.install (modules/system-manager.nix).
# The former programs.nixrecord.enable / programs.nixrecord.package paths
# still work via mkRenamedOptionModule below — they warn and forward here.
{
  config,
  lib,
  pkgs,
  ...
}:
{
  imports = [
    (lib.mkRenamedOptionModule [ "programs" "nixrecord" "enable" ] [ "nixrecord" "enable" ])
    (lib.mkRenamedOptionModule [ "programs" "nixrecord" "package" ] [ "nixrecord" "package" ])
  ];

  options.nixrecord = {
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.obs-studio;
      defaultText = lib.literalExpression "pkgs.obs-studio";
      description = ''
        The OBS Studio package to install at the system level. Shared with the
        config-generation layer (`home/nixrecord.nix`), which declares it but
        installs nothing, so both planes refer to one `nixrecord.package` name.
        (Formerly `programs.nixrecord.package`; the old path still works and warns.)
      '';
    };

    enable = lib.mkEnableOption ''
      installing OBS Studio at the system level via nixpkgs' pkgs.obs-studio.
      Does not generate config — see homeManagerModules.nixrecord for that.
      (Formerly `programs.nixrecord.enable`; the old path still works and warns.)
    '';
  };
}
