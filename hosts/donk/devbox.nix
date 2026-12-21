# Always-on remote devbox
{
  inputs,
  lib,
  pkgs,
  username,
  ...
}: {
  # Native SSH for Rex, reachable only through WARP
  services.openssh = {
    enable = true;
    startWhenNeeded = true;
    openFirewall = false;
    authorizedKeysFiles = lib.mkForce ["%h/.ssh/rex_mesh_authorized_keys"];
    settings = {
      AllowUsers = [username];
      # Rex on iOS requires the non-ETM fallback. Prefer NixOS's defaults.
      Macs = [
        "hmac-sha2-512-etm@openssh.com"
        "hmac-sha2-256-etm@openssh.com"
        "umac-128-etm@openssh.com"
        "hmac-sha2-256"
      ];
      PermitRootLogin = "no";
      AuthenticationMethods = "publickey";
      PubkeyAuthentication = true;
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      AllowAgentForwarding = false;
      X11Forwarding = false;
    };
  };
  networking.firewall.interfaces.CloudflareWARP.allowedTCPPorts = [22];

  # Never sleep
  services.logind.settings.Login = {
    HandleLidSwitch = "ignore";
    HandleLidSwitchExternalPower = "ignore";
    HandleLidSwitchDocked = "ignore";
  };
  systemd.targets = {
    sleep.enable = false;
    suspend.enable = false;
    hibernate.enable = false;
    hybrid-sleep.enable = false;
  };

  networking.networkmanager.wifi.powersave = false;
  networking.networkmanager.settings.main.autoconnect-retries-default = 0;
  # Not the router's DNS, on every network
  networking.networkmanager.settings."global-dns-domain-*".servers = "1.1.1.1,1.0.0.1,2606:4700:4700::1111,2606:4700:4700::1001";
  # resolvconf restarts it on every DNS change
  systemd.services.nscd.startLimitIntervalSec = 0;
  # Agents fill /tmp; ignore directory atime, which any listing refreshes
  systemd.tmpfiles.rules = [
    "q /tmp 1777 root root abcmBM:3d"
    # Claude Code scratchpads
    "e /tmp/claude-* - - - abcmBM:14d"
  ];

  # Reboot if the kernel hangs
  systemd.settings.Manager = {
    RuntimeWatchdogSec = "30s";
    RebootWatchdogSec = "10min";
  };

  systemd.oomd.enableUserSlices = true;
  # Kill the biggest swap user at 90% swap, before the box freezes
  systemd.slices."-".sliceConfig.ManagedOOMSwap = "kill";
  # Per-cgroup memory/CPU history: `below replay -t "2h ago"`
  services.below = {
    enable = true;
    compression.enable = true;
    # Uncompressed it wrote ~30G/day here
    retention.size = 10 * 1024 * 1024 * 1024;
  };

  # Keep agent builds from starving the box
  nix.settings = {
    max-jobs = 4;
    cores = 4;
    min-free = 20 * 1024 * 1024 * 1024;
    max-free = 60 * 1024 * 1024 * 1024;
  };
  nix.daemonCPUSchedPolicy = "batch";
  nix.daemonIOSchedClass = "idle";
  systemd.services.nix-daemon.serviceConfig = {
    MemoryHigh = "16G";
    MemoryMax = "20G";
  };

  home-manager.users.${username} = {
    config,
    pkgs,
    ...
  }: let
    tmux = "${config.programs.tmux.package}/bin/tmux";

    # After each resurrect save: record the Claude / Codex session in each pane
    agentsSave = pkgs.writeShellScript "tmux-agents-save" ''
      set -u
      dir=$(${tmux} show -gqv @agents-state-dir); dir=''${dir:-$HOME/.local/state/tmux-agents}
      mkdir -p "$dir"
      declare -A pos
      while read -r pid p; do pos[$pid]=$p; done \
        < <(${tmux} list-panes -a -F '#{pane_pid} #{session_name}:#{window_index}.#{pane_index}')
      pane_of() {
        local p=$1
        while [ -n "$p" ] && [ "$p" -gt 1 ]; do
          [ -n "''${pos[$p]:-}" ] && { echo "''${pos[$p]}"; return; }
          p=$(sed 's/.*) //' "/proc/$p/stat" 2>/dev/null | cut -d' ' -f2)
        done
      }
      keep() {
        local tool=$1; shift; local out=()
        while [ $# -gt 0 ]; do
          case "$tool:$1" in
            claude:--dangerously-skip-permissions | claude:--allow-dangerously-skip-permissions | \
            claude:--chrome | claude:--no-chrome | codex:--yolo | codex:--search | \
            codex:--dangerously-bypass-approvals-and-sandbox) out+=("$1") ;;
            claude:--permission-mode | claude:--model | codex:-m | codex:--model | codex:-s | \
            codex:--sandbox | codex:-a | codex:--ask-for-approval) out+=("$1" "''${2:-}"); shift ;;
          esac
          shift
        done
        echo "''${out[*]:-}"
      }
      tmp=$(mktemp "$dir/.panes.XXXXXX")
      for d in /proc/[0-9]*; do
        pid=''${d#/proc/}
        mapfile -d "" -t argv < "$d/cmdline" 2>/dev/null || continue
        [ ''${#argv[@]} -gt 0 ] || continue
        name=''${argv[0]##*/}; sid=""; tool=""; home=""
        case "$name" in
          claude | .claude-wrapped)
            tool=claude
            sid=$(${pkgs.jq}/bin/jq -r '.sessionId // empty' "$HOME/.claude/sessions/$pid.json" 2>/dev/null) ;;
          codex | .codex-wrapped)
            case "''${argv[1]:-}" in "" | -* | resume) ;; *) continue ;; esac
            tool=codex
            home=$(tr '\0' '\n' < "$d/environ" 2>/dev/null | sed -n 's/^CODEX_HOME=//p')
            sid=$(for f in "$d"/fd/*; do readlink "$f"; done 2>/dev/null |
              grep -o 'rollout-.*-[0-9a-f-]\{36\}\.jsonl$' | tail -1 |
              grep -o '[0-9a-f-]\{36\}\.jsonl$' | sed 's/\.jsonl$//') ;;
          *) continue ;;
        esac
        p=$(pane_of "$pid"); [ -n "$p" ] || continue
        printf '%s\t%s\t%s\t%s\t%s\n' "$p" "$tool" "$sid" "$(keep "$tool" "''${argv[@]:1}")" "$home" >> "$tmp"
      done
      mv "$tmp" "$dir/panes.tsv"
    '';

    # Runs in restored panes: resume that pane's session
    agentsRestore = pkgs.writeShellScript "tmux-agents-restore" ''
      tool=$1
      dir=$(${tmux} show -gqv @agents-state-dir); dir=''${dir:-$HOME/.local/state/tmux-agents}
      me=$(${tmux} display -p -t "$TMUX_PANE" '#{session_name}:#{window_index}.#{pane_index}')
      # one field per line: read with IFS=tab would merge empty fields
      { read -r sid; read -r flags; read -r home; } < <(${pkgs.gawk}/bin/awk -F'\t' -v p="$me" -v t="$tool" \
        '$1 == p && $2 == t {r = $3 "\n" $4 "\n" $5} END {print r}' "$dir/panes.tsv" 2>/dev/null)
      case "$tool" in
        claude)
          if [ -n "''${sid:-}" ]; then
            # Still bound to its worktree: resume from the main checkout so Claude Code re-enters it
            main=''${PWD%%/.claude/worktrees/*}
            for t in "$HOME"/.claude/projects/*/"$sid".jsonl; do
              [ "$main" != "$PWD" ] && grep '"type":"worktree-state"' "$t" 2>/dev/null | tail -1 |
                grep -qF "\"originalCwd\":\"$main\"" && cd "$main" || true
            done
            exec claude $flags --resume "$sid"
          fi
          exec claude --allow-dangerously-skip-permissions --continue ;;
        codex)
          if [ -n "$home" ]; then export CODEX_HOME=$home; fi
          # Codex exits if it can't reach its backend on startup
          until ${pkgs.curl}/bin/curl -so /dev/null -m 5 https://chatgpt.com; do echo "Waiting for network"; sleep 10; done
          if [ -n "''${sid:-}" ]; then exec codex resume $flags "$sid"; fi
          exec codex resume --last ;;
      esac
    '';
  in {
    imports = [inputs.rex.homeModules.default];

    # Rex server for the Mac and iPhone apps (ssh://); runs while logged out via linger
    services.rex.enable = true;

    programs.tmux.plugins = with pkgs.tmuxPlugins; [
      {
        plugin = resurrect;
        extraConfig = ''
          set -g @resurrect-capture-pane-contents 'on'
          set -g @resurrect-processes '"~claude->${agentsRestore} claude" "~codex->${agentsRestore} codex"'
          set -g @resurrect-hook-post-save-all '${agentsSave}'
        '';
      }
      {
        plugin = continuum;
        extraConfig = ''
          set -g @continuum-restore 'on'
          set -g @continuum-save-interval '15'
        '';
      }
    ];

    # Claude Remote Control for ~/Veria: start sessions on donk from the app
    systemd.user.services.claude-rc = {
      Unit = {
        Description = "Claude Remote Control (~/Veria)";
        After = ["network-online.target"];
        # restarting would end its running sessions
        X-SwitchMethod = "keep-old";
      };
      Service = {
        WorkingDirectory = "%h/Veria";
        # login shell for the full user environment
        ExecStart = "${pkgs.bash}/bin/bash -lc 'exec claude --allow-dangerously-skip-permissions remote-control'";
        Restart = "always";
        RestartSec = 10;
        # stdout is its TUI redrawing every second; errors still reach the journal
        StandardOutput = "null";
        StandardError = "journal";
      };
      Install.WantedBy = ["default.target"];
    };

    systemd.user.services.tmux-main = {
      Unit = {
        Description = "tmux session main";
        # restarting would kill everything inside
        X-SwitchMethod = "keep-old";
      };
      Service = {
        Type = "oneshot";
        RemainAfterExit = true;
        WorkingDirectory = "%h";
        # sway's terminal may have created it first
        ExecStart = "${pkgs.bash}/bin/bash -lc '${tmux} has-session -t main 2>/dev/null || ${tmux} new-session -d -s main'";
        ExecStop = "${tmux} kill-session -t main";
      };
      Install.WantedBy = ["default.target"];
    };
  };

  users.users.${username}.linger = true;

  # 60% charge cap; Quiet on battery and overnight, Balanced 09-21 on AC
  systemd.services.asus-power-profile = {
    description = "Apply ASUS charge limit and time-of-day power profile";
    after = ["asusd.service"];
    wants = ["asusd.service"];
    wantedBy = ["multi-user.target"];
    path = [pkgs.asusctl pkgs.coreutils];
    script = ''
      asusctl battery limit 60
      asusctl profile set --battery Quiet
      hour=$(date +%-H)
      if [ "$hour" -ge 21 ] || [ "$hour" -lt 9 ]; then
        asusctl profile set --ac Quiet
      else
        asusctl profile set --ac Balanced
      fi
    '';
    serviceConfig = {
      Type = "oneshot";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };
  systemd.timers.asus-power-profile = {
    wantedBy = ["timers.target"];
    timerConfig.OnCalendar = ["*-*-* 09:00:00" "*-*-* 21:00:00"];
  };
}
