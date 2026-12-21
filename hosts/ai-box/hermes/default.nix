# Hermes Agent (github.com/NousResearch/hermes-agent): Alex's always-on agent.
#
# Secrets never live in this repo or the Nix store. The only secret on disk is
# the 1Password service-account token in /etc/hermes/op-service-account.env
# (root-only, scoped to the `ai-assistant` vault). At boot, hermes-secrets
# fetches everything else from that vault into a RAM-only env file.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.hermes-agent;
  hermesHome = "${cfg.stateDir}/.hermes";
  workspace = "${cfg.stateDir}/workspace";

  # The agent may edit its instructions on disk (and keeps a PR in sync), so
  # these are installed only when the repo's version changes, not on every
  # activation. Stamps are root-owned so the agent can't suppress an update.
  # The last one is every coding agent's (../agents): each vendor links its own
  # user-level instructions file to it.
  instructions = {
    "${hermesHome}/SOUL.md" = ./SOUL.md;
    "${workspace}/AGENTS.md" = ./AGENTS.md;
    "${cfg.stateDir}/.agents/AGENTS.md" = ../agents/AGENTS.md;
  };
  stampDir = "/var/lib/hermes-instructions";

  serviceAccountEnv = "/etc/hermes/op-service-account.env";
  secretsDir = "/run/hermes-secrets";

  # `op inject` template: only references, no secrets. Items live in the
  # ai-assistant vault; IDs instead of titles so renames don't break boot.
  secretsTemplate = pkgs.writeText "hermes-secrets.tpl" ''
    # Claude Pro/Team subscription OAuth token for Hermes and Claude Code
    CLAUDE_CODE_OAUTH_TOKEN={{ op://ai-assistant/rbwlszwhjq7fyx75xzup2awm4a/oauth_token }}
    ANTHROPIC_TOKEN={{ op://ai-assistant/rbwlszwhjq7fyx75xzup2awm4a/oauth_token }}

    # "Discord bot": token and Alex's user ID (the only allowed user). The home channel, where
    # messages Hermes starts on its own go, is #general in Alex's server (a channel ID, not a
    # secret); the vault item's channel_id is the old DM.
    DISCORD_BOT_TOKEN={{ op://ai-assistant/4mwy5sy5dcie5fnlf5jwzxemuy/credential }}
    DISCORD_ALLOWED_USERS={{ op://ai-assistant/4mwy5sy5dcie5fnlf5jwzxemuy/user_id }}
    DISCORD_HOME_CHANNEL=1467314256126148753

    # "Cloudflare Tunnel"
    CLOUDFLARE_TUNNEL_TOKEN={{ op://ai-assistant/pb7y4zmd5omz4jq5crf7h3fqsa/token }}

    # "Cloudflare Access" (Service Token)
    CF_ACCESS_CLIENT_ID={{ op://ai-assistant/mikp2glua2oqvkkvqbmwvntmje/client_id }}
    CF_ACCESS_CLIENT_SECRET={{ op://ai-assistant/mikp2glua2oqvkkvqbmwvntmje/client_secret }}

    ${config.aiBox.hermesSecrets}

  '';

  # `op` for the vault backend and the terminal. Hermes passes OP_SERVICE_ACCOUNT_TOKEN to no
  # process it starts (GHSA-rhgp-j443-p4rf), so op reads it from the secrets file when its caller
  # has none. Anything running as hermes can read the secrets file.
  opWrapper = pkgs.writeShellScriptBin "op" ''
    if [ -z "''${OP_SERVICE_ACCOUNT_TOKEN:-}" ] && [ -r ${secretsDir}/env ]; then
      export OP_SERVICE_ACCOUNT_TOKEN=$(${pkgs.gnused}/bin/sed -n 's/^OP_SERVICE_ACCOUNT_TOKEN=//p' ${secretsDir}/env)
    fi
    exec ${pkgs._1password-cli}/bin/op "$@"
  '';

  # Provider presets driven by `aiBox.defaultProvider` (hosts/ai-box/default.nix). Both branches
  # set the exact same keys because `services.hermes-agent.settings` deep-merges into config.yaml
  # (a missing key like base_url would otherwise linger on disk across switches).
  providerPresets = {
    claude = {
      model = {
        default = "claude-opus-5-5";
        provider = "anthropic";
        base_url = "https://api.anthropic.com";
      };
      cron = {
        model = "claude-sonnet-5-5";
        model_provider = "anthropic";
      };
    };
    antigravity = {
      model = {
        # Gemini 4 Neon through the Antigravity subscription plugin (agy): uses the large Gemini
        # quota pool (12x-24x the 3P/Claude pool, which exhausted in <1h on Opus), $0 API cost.
        default = "gemini-4-neon";
        provider = "antigravity-subscription-directsdk";
        base_url = "agy://local";
      };
      cron = {
        model = "gemini-3.8-flash";
        model_provider = "antigravity-subscription-directsdk";
      };
    };
  };
  activeProvider = providerPresets.${config.aiBox.defaultProvider};

in
{
  imports = [
    inputs.hermes-agent.nixosModules.default
    ./system-commands.nix # ai-box-switch / ai-box-test / ai-box-reboot
    ./cron-jobs.nix # aiBox.hermesCron: declarative monitor-mode cron jobs
    ./desk-idle # the desk's hourly sleep check (aiBox.hermesCron.desk-idle)
    ./board-keeper # keeps in-flight work from being forgotten (aiBox.hermesCron.board-keeper)
    ./usage-alert # disk and memory over 95%: Discord report (aiBox.hermesCron.usage-alert)
    ./home.nix # home-manager: git, gh (the coding agents: ../agents)
    ./arm-alert # the desk arm's alerts and an arm stuck out of its rest: Discord report
    ./email.nix # the agent's Gmail: email gateway, notify-alex, himalaya
    ./discord-tool # discord-tool: Discord actions beyond Hermes's tools (rename, list threads; react)
    ./github # GitHub as ailex-agent: gh, git identity
    ./card-lane # kanban cards assigned to coder run on the agent runner (aiBox.agents.cardLane)
    {
      # More `op inject` lines for the secrets file from feature modules (e.g.
      # ./email.nix): vault references only, never secrets.
      options.aiBox.hermesSecrets = lib.mkOption {
        type = lib.types.lines;
        default = "";
      };
    }
  ];

  services.hermes-agent = {
    enable = true;
    # Puts the gateway's own hermes build on PATH (and HERMES_HOME system-wide),
    # so scripts and apps (e.g. sites/hermes, the web dashboard) run `hermes`
    # instead of digging the store path out of the service.
    addToSystemPackages = true;

    settings = {
      # Hermes shows some hints once (e.g. the first time Alex messages while
      # it's busy) and records them as seen in config.yaml. That file is
      # regenerated from these settings, so mark them seen here, or they'd
      # come back after every reboot.
      onboarding.seen = {
        busy_input_prompt = true;
        profile_build_offered = true;
      };
      # Main model for conversations Alex starts, driven by `aiBox.defaultProvider`.
      inherit (activeProvider) model;

      # Native vision (no lossy text description). Set to "auto" explicitly rather than
      # deleting the key, for the same deep-merge reason.
      agent = {
        image_input_mode = "auto";
        # Alex: always high effort for main conversations (Hermes defaults to medium).
        reasoning_effort = "high";
      };
      delegation.reasoning_effort = "high";

      # Ended sessions are deleted after 90 days (pruning is opt-in, #139762), so state.db stays
      # bounded.
      sessions.auto_prune = true;

      # Alex's Discord server is private and only for talking to Hermes, so Hermes answers
      # every message there without an @mention.
      discord = {
        require_mention = false;
        # Every discord tool action (threads, messages, channels, pins, roles), so set an
        # explicit empty value: deep-merge would keep an older allowlist otherwise.
        server_actions = "";
        # #general: Hermes can't post into a thread it creates, so it writes the thread's
        # starting context to a file, and a conversation in that thread reads it first.
        # Threads inherit their parent channel's prompt.
        channel_prompts."1467314256126148753" = ''
          A conversation in a thread here is about one topic. If a brief for this thread exists
          at /var/lib/hermes/workspace/threads/<thread id>.md (the thread id is in the session
          context), read it before your first answer: Hermes wrote it when it opened the thread,
          and it holds the topic's state, docs and open questions.
        '';
      };
      # Alex wants every Hermes-native tool on Discord. An explicit list opts in the ones Hermes
      # keeps off by default (discord, discord_admin, kanban, stt, video, video_gen, x_search)
      # on top of the platform's usual set (context_engine needs no entry: since v1.0.3 it is on
      # whenever context.engine names a plugin engine); a tool whose provider or key is
      # missing stays hidden on its own.
      platform_toolsets.discord = [
        "hermes-discord"
        "kanban"
        "stt"
        "video"
        "video_gen"
        "x_search"
      ];
      # One gateway for the default profile, as the box has always run: Hermes defaults both to
      # true. They were only in the on-disk config.yaml, which a fresh box regenerates without them.
      gateway = {
        multiplex_profiles = false;
        auto_multiplex_migration = false;
      };

      # Scheduled jobs only read, check, summarize, and report back: no
      # terminal, files, browser (which carries the vault), or delegation.
      platform_toolsets.cron = [
        "web"
        "vision"
        "session_search"
      ];
      cron = {
        allow_agent_scheduling = false;
        # A cheaper model is the default for every cron job (Alex, 11-16): Sonnet under claude,
        # Gemini 3.8 Flash under antigravity (the local Gemma twice switched the projector off
        # mid-session). aiBox.hermesCron jobs pin this same model, so `hermes cron list` shows
        # what each one runs.
        wrap_response = false;
      }
      // activeProvider.cron;

      kanban.auto_decompose = false;

      providers.local = {
        name = "local";
        base_url = "http://127.0.0.1:8080/v1";
      };

      # Persistent Chromium on virtual display with remote debugging (CDP)
      browser = {
        cdp_url = "http://127.0.0.1:9222";
      };

      # Website logins come from 1Password and are filled straight into the
      # browser; the model never sees them.
      vault.onepassword = {
        enabled = true;
        service_account_token_env = "OP_SERVICE_ACCOUNT_TOKEN";
        binary_path = "${opWrapper}/bin/op";
      };
      # Lets `claude` in the agent's terminal reach Claude, and gives curl access to
      # the Cloudflare Access service token. Cron has no terminal, so it never gets
      # these. The list replaces the one on disk.
      terminal.env_passthrough = [
        "CF_ACCESS_CLIENT_ID"
        "CF_ACCESS_CLIENT_SECRET"
        "CLAUDE_CODE_OAUTH_TOKEN"
      ];
    };

    # SOUL.md and AGENTS.md are installed by hermes-instructions below, not
    # with hermesHomeFiles/documents (those overwrite on every activation).
    workingDirectory = workspace;

    extraPackages = with pkgs; [
      opWrapper
      git
      jq
      just
      nix
      ripgrep
    ];
  };

  # Pull secrets from 1Password into RAM before the agent starts. Rotating a
  # secret = change it in 1Password, then `systemctl restart hermes-secrets
  # hermes-agent`.
  systemd.services.hermes-secrets = {
    description = "Fetch Hermes secrets from 1Password";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    before = [ "hermes-agent.service" ];
    requiredBy = [ "hermes-agent.service" ];
    path = [ pkgs._1password-cli ];
    # op needs a writable config dir and a system service has no $HOME
    environment.OP_CONFIG_DIR = "${secretsDir}/op";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      EnvironmentFile = serviceAccountEnv;
      RuntimeDirectory = "hermes-secrets";
      RuntimeDirectoryMode = "0750";
      UMask = "0077";
    };
    script = ''
      out=${secretsDir}/env
      mkdir -p -m 0700 "$OP_CONFIG_DIR"
      # The network can be up before DNS/TLS to 1Password works; retry briefly.
      for attempt in 1 2 3 4 5 6; do
        if op inject --force --in-file ${secretsTemplate} --out-file "$out.tmp"; then
          break
        fi
        [ "$attempt" = 6 ] && exit 1
        sleep 10
      done
      echo "OP_SERVICE_ACCOUNT_TOKEN=$OP_SERVICE_ACCOUNT_TOKEN" >> "$out.tmp"
      chgrp ${cfg.group} "$out.tmp" ${secretsDir}
      chmod 0640 "$out.tmp"
      mv "$out.tmp" "$out"
    '';
  };

  # Since v1.0.8 the module sets up ~/.hermes as the hermes user, which can't write the
  # directories older modules made as root (scripts/, hooks/): the monitor scripts would stop
  # updating. Hand them to hermes first, and drop the discord-thread-close hook, a root-made
  # leftover of the thread closing that discord-tool dropped (8f5f828). One-time: remove once
  # this has run on ai-box.
  system.activationScripts.hermes-home-owner = lib.stringAfter [ "users" ] ''
    if [ ! -L ${hermesHome}/hooks ]; then
      rm -rf ${hermesHome}/hooks/discord-thread-close
    fi
    for d in ${hermesHome}/scripts ${hermesHome}/hooks; do
      if [ -d "$d" ] && [ ! -L "$d" ]; then chown ${cfg.user}:${cfg.group} "$d"; fi
    done
  '';
  system.activationScripts.hermes-agent-setup.deps = [ "hermes-home-owner" ];

  system.activationScripts.hermes-instructions = lib.stringAfter [ "hermes-agent-setup" ] ''
    mkdir -p ${stampDir}
    chmod 0700 ${stampDir}
    ${lib.concatStrings (
      lib.mapAttrsToList (dst: src: ''
        stamp=${stampDir}/$(echo ${dst} | tr / _).sha256
        if [ ! -e ${dst} ] || [ "$(cat "$stamp" 2>/dev/null)" != "${builtins.hashFile "sha256" src}" ]; then
          install -o ${cfg.user} -g ${cfg.group} -m 0660 -D ${src} ${dst}
          echo ${builtins.hashFile "sha256" src} > "$stamp"
        fi
      '') instructions
    )}
  '';

  system.activationScripts.hermes-custom-skills = lib.stringAfter [ "hermes-agent-setup" ] ''
    if [ -d "${./skills}" ]; then
      mkdir -p "${hermesHome}/skills"
      cp -r --no-preserve=mode,ownership "${./skills}"/* "${hermesHome}/skills/"
      chown -R ${cfg.user}:${cfg.group} "${hermesHome}/skills"
    fi
  '';

  systemd.services.hermes-agent = {
    wants = [ "hermes-secrets.service" ];
    after = [ "hermes-secrets.service" ];
    # Claude Code's .claude.json in ~/.claude, as for every claude on its PATH (agents/claude).
    environment.CLAUDE_CONFIG_DIR = "${cfg.stateDir}/.claude";
    serviceConfig = {
      EnvironmentFile = [ "${secretsDir}/env" ];
      NoNewPrivileges = lib.mkForce false;
      ProtectSystem = lib.mkForce false;
    };
  };

  # The gateway's control socket needs a home its group can't write, as the group has other
  # members (caddy). The module makes the home 2770; this takes group write off the home alone.
  system.activationScripts.hermes-home-mode = lib.stringAfter [ "hermes-agent-setup" ] ''
    chmod g-w ${hermesHome}
  '';
  systemd.tmpfiles.rules = [ "z ${hermesHome} 2750 ${cfg.user} ${cfg.group} - -" ];

  users.users.${cfg.user}.extraGroups = [ "video" ];
}
