{
  lib,
  stdenv,
  fetchFromGitHub,
  rustPlatform,
  pkg-config,
  openssl,
  libcap,
  mkRustyV8Archive,
  version ? null,
  src ? null,
  sourceRoot ? null,
  cargoHash ? null,
  cargoDeps ? null,
  codexSrc ? null,
  codexBwrapSourceDir ? null,
  librusty_v8 ? null,
}:
let
  versionData = builtins.fromJSON (builtins.readFile ./hashes.json);
  inherit (versionData)
    hash
    codexOwner
    codexRev
    codexSrcHash
    ;
  resolvedVersion = if version == null then versionData.version else version;
  resolvedSrc =
    if src == null then
      fetchFromGitHub {
        owner = "zed-industries";
        repo = "codex-acp";
        rev = "v${resolvedVersion}";
        inherit hash;
      }
    else
      src;
  resolvedCargoHash = if cargoHash == null then versionData.cargoHash else cargoHash;

  # codex-linux-sandbox's build.rs compiles a vendored copy of bubblewrap (with
  # patches) that lives in codex-rs/vendor/bubblewrap in the main codex repo.
  # Cargo vendoring flattens the workspace so this directory is missing; we
  # fetch the codex source at the pinned rev to provide it via
  # CODEX_BWRAP_SOURCE_DIR.
  defaultCodexSrc = fetchFromGitHub {
    owner = codexOwner;
    repo = "codex";
    rev = codexRev;
    hash = codexSrcHash;
  };
  resolvedCodexSrc = if codexSrc == null then defaultCodexSrc else codexSrc;
  resolvedCodexBwrapSourceDir =
    if codexBwrapSourceDir == null then
      "${resolvedCodexSrc}/codex-rs/vendor/bubblewrap"
    else
      codexBwrapSourceDir;

  # The v8 crate downloads a prebuilt static library at build time. Fetch it
  # as a fixed-output derivation so the build stays sandboxed.
  librusty_v8VersionData = versionData.librusty_v8;
  defaultLibrustyV8 = mkRustyV8Archive librusty_v8VersionData;
  resolvedLibrustyV8 = if librusty_v8 == null then defaultLibrustyV8 else librusty_v8;
in
rustPlatform.buildRustPackage (
  {
    pname = "codex-acp";
    version = resolvedVersion;
    src = resolvedSrc;

    env = {
      RUSTY_V8_ARCHIVE = resolvedLibrustyV8;
    }
    // lib.optionalAttrs stdenv.hostPlatform.isLinux {
      # Point the codex-linux-sandbox build.rs at the vendored bubblewrap source
      CODEX_BWRAP_SOURCE_DIR = resolvedCodexBwrapSourceDir;
    };

    nativeBuildInputs = [
      pkg-config
    ];

    buildInputs = [
      openssl
    ]
    ++ lib.optionals stdenv.hostPlatform.isLinux [
      libcap
    ];

    doCheck = false;

    passthru = {
      category = "ACP Ecosystem";
      inherit mkRustyV8Archive;
      librusty_v8 = resolvedLibrustyV8;
    };

    meta = with lib; {
      description = "An ACP-compatible coding agent powered by Codex";
      homepage = "https://github.com/zed-industries/codex-acp";
      changelog = "https://github.com/zed-industries/codex-acp/releases/tag/v${resolvedVersion}";
      license = licenses.asl20;
      maintainers = with maintainers; [ ];
      platforms = platforms.unix;
      sourceProvenance = with sourceTypes; [
        fromSource
        binaryNativeCode
      ];
      mainProgram = "codex-acp";
    };
  }
  // lib.optionalAttrs (sourceRoot != null) { inherit sourceRoot; }
  // (if cargoDeps == null then { cargoHash = resolvedCargoHash; } else { inherit cargoDeps; })
)
