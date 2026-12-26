{ pkgs, lib, multiverse, ... }:

let
  # Keep profile names in sync with the Buildkite matrix and `just test-matrix`.
  gleamPackages = {
    "1.18" = multiverse.gleam."1.18.1";
    "1.19" = multiverse.gleam."1.19.2";
  };

  otpPackages = {
    "28" = pkgs.beam28Packages.erlang;
    "29" = pkgs.beam29Packages.erlang;
  };

  gleamProfiles = lib.concatMapAttrs (line: package: {
    "gleam-${line}".module.languages.gleam.package = package;
  }) gleamPackages;

  otpProfiles = lib.concatMapAttrs (major: package: {
    "otp-${major}".module = {
      languages.erlang.package = package;
      languages.erlang.lsp.enable = false;
    };
  }) otpPackages;
in
{
  languages.gleam.enable = true;

  packages = with pkgs; [
    just
    dprint
    git
    buildkite-cli
  ];

  profiles = gleamProfiles // otpProfiles;
}

