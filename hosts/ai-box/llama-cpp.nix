# Local LLM service running llama.cpp with CUDA (sm_87) on the Jetson AGX Orin.
# Serves Gemma 4 26B-A4B for background scheduled jobs with a 256K context window.
#
# llama.cpp is the release's 1.0.0, which has the SWA checkpoint fix (ggml-org/llama.cpp#23981,
# b9473; before it, restoring a context checkpoint into the SWA cache aborted with "checkpoint
# size mismatch" once a few slots were busy). It's built from its own instance of the release
# with jetpack-nixos's nixpkgs arguments plus cuda_compat: the release's CUDA is 12.9, which
# JetPack 6's 12.6 driver runs only through cuda_compat, and the system's pkgs leaves it off.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  jetpack = config.hardware.nvidia-jetpack;
  jetpackArgs = inputs.jetpack-nixos.lib.nixpkgsArgsFor {
    inherit (jetpack) majorVersion;
    socType = inputs.jetpack-nixos.lib.socTypeForSom jetpack.som;
  };
  cudaPkgs = import inputs.nixpkgs {
    inherit (pkgs.stdenv.hostPlatform) system;
    inherit (jetpackArgs) overlays;
    config = jetpackArgs.config // {
      cudaSupport = true;
      # The CUDA libraries' licences.
      allowUnfree = true;
      enableCudaDriverCompat = true;
    };
  };
in
{
  services.llama-cpp = {
    enable = true;
    package = cudaPkgs.llama-cpp;
    # Each setting is passed as `--<name> <value>`.
    settings = {
      host = "127.0.0.1";
      port = 8080;
      hf-repo = "unsloth/gemma-4-26B-A4B-it-GGUF:UD-Q4_K_M";
      ctx-size = 262144;
      cache-type-k = "q8_0";
      cache-type-v = "q8_0";
      n-gpu-layers = 999;
      flash-attn = "on";
      # A small host-RAM prompt cache. The default (8192 MiB) fills within an hour of every
      # start and then holds ~8 GB of RAM for good (RSS ~23 -> ~31.5 GB), which the box's test
      # runs need. The prompts here are short (p50 ~380, max ~7k tokens), so a cache hit saves
      # a second or two at most. Not 0: without a cache, a slot that takes a new prompt keeps
      # the old one and restores a context checkpoint to reuse the ~13 tokens of chat template,
      # on nearly every request, which was slower.
      cache-ram = 1024;
      # Unload the model after 10 idle minutes (~23 GB back); the next request reloads it.
      sleep-idle-seconds = 600;
      alias = "gemma-4-26b-a4b";
    };
  };

  systemd.services.llama-cpp.serviceConfig = {
    # On Jetson AGX Orin, GPU access (/dev/nvmap, /dev/nvhost-*) requires group 'video'
    SupplementaryGroups = [ "video" ];
    TimeoutStartSec = 1800;
    # The module waits 300 s before a restart, 5 min with no local LLM after a crash.
    RestartSec = lib.mkForce 5;
  };
}
