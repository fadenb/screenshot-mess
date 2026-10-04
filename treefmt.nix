{
  projectRootFile = "flake.nix";
  programs.nixfmt.enable = true;
  settings.global.excludes = [
    "IMPLEMENTATION_PROGRESS.md"
    ".build/**"
    ".direnv/**"
    ".local/**"
    "result*"
  ];
}
