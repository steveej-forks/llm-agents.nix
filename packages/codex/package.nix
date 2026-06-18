{
  lib,
  stdenv,
  fetchFromGitHub,
  fetchzip,
  installShellFiles,
  makeWrapper,
  rustPlatform,
  pkg-config,
  openssl,
  bubblewrap,
  libcap,
  versionCheckHook,
  mkRustyV8Archive,
  version ? null,
  src ? null,
  sourceRoot ? null,
  cargoHash ? null,
  cargoDeps ? null,
  preBuild ? null,
  doInstallCheck ? true,
  librusty_v8 ? null,
  installShellCompletions ? stdenv.buildPlatform.canExecute stdenv.hostPlatform,
}:

let
  versionData = builtins.fromJSON (builtins.readFile ./hashes.json);
  inherit (versionData) hash;
  resolvedVersion = if version == null then versionData.version else version;
  resolvedSrc =
    if src == null then
      fetchFromGitHub {
        owner = "openai";
        repo = "codex";
        tag = "rust-v${resolvedVersion}";
        inherit hash;
      }
    else
      src;
  resolvedSourceRoot = if sourceRoot == null then "source/codex-rs" else sourceRoot;
  resolvedCargoHash = if cargoHash == null then versionData.cargoHash else cargoHash;

  # The v8 crate downloads a prebuilt static library at build time. Fetch it
  # as a fixed-output derivation so the build stays sandboxed.
  defaultLibrustyV8 = mkRustyV8Archive versionData.librusty_v8;
  resolvedLibrustyV8 = if librusty_v8 == null then defaultLibrustyV8 else librusty_v8;

  # codex-realtime-webrtc pulls in livekit's webrtc-sys on macOS, whose
  # build.rs would download a ~300MB prebuilt libwebrtc archive at build
  # time. Prefetch it as a fixed-output derivation and point the crate at
  # it via LK_CUSTOM_WEBRTC so the build stays sandboxed.
  livekitWebrtcTriple =
    {
      x86_64-darwin = "mac-x64";
      aarch64-darwin = "mac-arm64";
    }
    .${stdenv.hostPlatform.system} or null;
  livekitWebrtc =
    if livekitWebrtcTriple == null then
      null
    else
      fetchzip {
        name = "livekit-webrtc-${versionData.livekit_webrtc.tag}-${livekitWebrtcTriple}";
        url = "https://github.com/livekit/rust-sdks/releases/download/${versionData.livekit_webrtc.tag}/webrtc-${livekitWebrtcTriple}-release.zip";
        hash = versionData.livekit_webrtc.hashes.${stdenv.hostPlatform.system};
        meta.sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
      };

  defaultPreBuild = ''
    # Upstream's low codegen-units (4 since 0.140.0) makes late-stage rustc
    # hold large IR modules, peaking at ~12 GiB and OOMing our 16 GiB aarch64
    # builder. Raise to 16 to bound memory; __TEXT still stays below the
    # 128 MiB ARM64 branch range the Mach-O linker hit on aarch64-darwin (#4417).
    substituteInPlace Cargo.toml \
      --replace-fail 'codegen-units = 4' 'codegen-units = 16'
  '';
  resolvedPreBuild = if preBuild == null then defaultPreBuild else preBuild;
in
rustPlatform.buildRustPackage (
  {
    pname = "codex";
    version = resolvedVersion;
    src = resolvedSrc;

    sourceRoot = resolvedSourceRoot;

    cargoBuildFlags = [
      "--package"
      "codex-cli"
    ];

    nativeBuildInputs = [
      installShellFiles
      makeWrapper
      pkg-config
    ]
    ++ lib.optionals stdenv.hostPlatform.isDarwin [
      # Unable to find libclang: "couldn't find any valid shared libraries matching: ['libclang.dylib']
      rustPlatform.bindgenHook
    ];

    buildInputs = [ openssl ] ++ lib.optionals stdenv.hostPlatform.isLinux [ libcap ];

    env = {
      RUSTY_V8_ARCHIVE = resolvedLibrustyV8;
      # Cap concurrent rustc jobs to keep peak RSS bounded with ThinLTO on the
      # 16 GiB aarch64 builder.
      CARGO_BUILD_JOBS = "2";
      # Drop debuginfo from the shipped binary; combined with ThinLTO this
      # keeps the codex __TEXT segment well below the 128 MiB ARM64 branch
      # limit on aarch64-darwin.
      CARGO_PROFILE_RELEASE_DEBUG = "false";
      CARGO_PROFILE_RELEASE_STRIP = "symbols";
    }
    // lib.optionalAttrs (livekitWebrtc != null) {
      LK_CUSTOM_WEBRTC = livekitWebrtc;
    };

    preBuild = resolvedPreBuild;

    postFixup = lib.optionalString stdenv.hostPlatform.isLinux ''
      mkdir -p $out/codex-resources
      ln -s ${lib.getExe bubblewrap} $out/codex-resources/bwrap

      wrapProgram $out/bin/codex \
        --prefix PATH : ${lib.makeBinPath [ bubblewrap ]}
    '';

    doCheck = false;

    postInstall = lib.optionalString installShellCompletions ''
      installShellCompletion --cmd codex \
        --bash <($out/bin/codex completion bash) \
        --fish <($out/bin/codex completion fish) \
        --zsh <($out/bin/codex completion zsh)
    '';

    inherit doInstallCheck;
    nativeInstallCheckInputs = [ versionCheckHook ];

    passthru = {
      category = "AI Coding Agents";
      inherit mkRustyV8Archive;
      librusty_v8 = resolvedLibrustyV8;
    };

    meta = {
      description = "OpenAI Codex CLI - a coding agent that runs locally on your computer";
      homepage = "https://github.com/openai/codex";
      changelog = "https://github.com/openai/codex/releases/tag/rust-v${resolvedVersion}";
      sourceProvenance = with lib.sourceTypes; [
        fromSource
        binaryNativeCode # librusty_v8
      ];
      license = lib.licenses.asl20;
      mainProgram = "codex";
      platforms = lib.platforms.unix;
    };
  }
  // (if cargoDeps == null then { cargoHash = resolvedCargoHash; } else { inherit cargoDeps; })
)
