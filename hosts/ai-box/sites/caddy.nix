# Dynamic reverse proxy for ai-box, with zero rebuilds or reloads.
#
#   <address>.alexthiele.io   a running instance: /run/sites/<address>/app.sock, the socket the
#                             apps runner gives it (ai-box-apps DR-41)
#   <address>.../_bus/        the bus gateway, same-origin on every instance's address (D13)
#   alexthiele.io             the portal instance
#
# An address with no running instance answers 502.
{ config, ... }:
let
  sites = config.aiBox.projects.sites.dir;
  run = "/run/sites";
in
{
  services.caddy = {
    enable = true;
    extraConfig = ''
      http:// {
        @subhost host *.alexthiele.io
        handle @subhost {
          # /_bus/ on every label, running instance or not: the gateway serves only the bus
          # (subscribe-only, NODE-26) and the whole domain is behind Cloudflare Access.
          @bus path /_bus/*
          handle @bus {
            reverse_proxy unix/${run}/.bus/app.sock
          }
          @instance {
            file {
              root ${run}
              try_files {labels.2}/
            }
          }
          handle @instance {
            reverse_proxy unix/${run}/{labels.2}/app.sock
          }
          handle {
            respond "{labels.2} isn't running" 502
          }
        }

        handle {
          reverse_proxy unix/${run}/portal/app.sock
        }
      }
    '';
  };

  users.users.caddy.extraGroups = [ "hermes" ];

  systemd.tmpfiles.rules = [
    "d ${sites} 0755 hermes hermes -"
  ];
}
