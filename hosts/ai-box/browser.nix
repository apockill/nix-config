# Headless Chromium on a virtual X11 display (Xvfb) with x11vnc (127.0.0.1:5900).
# Exposed to Hermes Agent over Chrome DevTools Protocol (CDP port 9222); web live-view
# routing is handled separately through the sites/Caddy framework.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  display = ":99";
  profileDir = "/var/lib/hermes/browser-profile";
in
{
  systemd.tmpfiles.rules = [
    "d ${profileDir} 0750 hermes hermes -"
  ];

  # 1. Virtual X11 display
  systemd.services.browser-xvfb = {
    description = "Virtual X11 display for agent browser";
    # 5 starts in 5 minutes leave it failed: RestartSec alone keeps it under the default limit.
    startLimitIntervalSec = 300;
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      User = "hermes";
      Group = "hermes";
      ExecStart = "${pkgs.xorg-server}/bin/Xvfb ${display} -screen 0 1280x800x24 -ac +extension GLX +render -noreset";
      Restart = "always";
      RestartSec = "2s";
    };
  };

  # 2. VNC server attached to virtual display
  systemd.services.browser-x11vnc = {
    description = "x11vnc server on virtual display";
    startLimitIntervalSec = 300;
    after = [ "browser-xvfb.service" ];
    requires = [ "browser-xvfb.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      User = "hermes";
      Group = "hermes";
      ExecStart = "${pkgs.x11vnc}/bin/x11vnc -display ${display} -forever -shared -nopw -listen 127.0.0.1 -rfbport 5900";
      Restart = "always";
      RestartSec = "2s";
    };
  };

  # 3. Chromium running on :99 with CDP exposed on localhost:9222
  systemd.services.browser-chromium = {
    description = "Chromium instance with CDP and persistent profile";
    startLimitIntervalSec = 300;
    after = [ "browser-xvfb.service" ];
    requires = [ "browser-xvfb.service" ];
    wantedBy = [ "multi-user.target" ];
    environment = {
      DISPLAY = display;
    };
    serviceConfig = {
      User = "hermes";
      Group = "hermes";
      Restart = "always";
      RestartSec = "5s";
      ExecStart = ''
        ${pkgs.chromium}/bin/chromium \
          --remote-debugging-port=9222 \
          --remote-debugging-address=127.0.0.1 \
          --user-data-dir=${profileDir} \
          --no-first-run \
          --no-default-browser-check \
          --disable-blink-features=AutomationControlled \
          --window-size=1280,800 \
          --window-position=0,0 \
          --use-angle=swiftshader \
          --enable-unsafe-swiftshader \
          --ignore-gpu-blocklist \
          about:blank
      '';
    };
  };
}
