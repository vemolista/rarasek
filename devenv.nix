{ pkgs, ... }:

{
  languages.gleam.enable = true;

  packages = with pkgs; [
    just
    dprint
    git
  ];
}

