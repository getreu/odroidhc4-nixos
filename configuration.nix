{
  config,
  lib,
  pkgs,
  ...
}:
{
  imports = [ ./hardware.nix ];

  system.stateVersion = "26.05";

  # ===== Nix daemon =====
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  nix.nixPath = [
    "nixpkgs=${builtins.unsafeDiscardStringContext (toString pkgs.path)}"
    "nixos-config=/etc/nixos/configuration.nix"
  ];

  # ===== Networking and SSH =====
  # Single network file — systemd-networkd applies only the FIRST matching .network
  # file per interface, so DHCP and static must live together.
  networking.hostName = "odroid-hc4";
  networking.useNetworkd = true;
  systemd.network.enable = true;
  systemd.network.networks."10-eth" = {
    matchConfig.Type = "ether"; # matches any Ethernet regardless of interface name
    networkConfig = {
      DHCP = "yes";
      Gateway = "192.168.12.1";
      DNS = "192.168.12.1";
    };
    # Static address always assigned regardless of DHCP outcome.
    addresses = [ { Address = "192.168.12.120/24"; } ];
    linkConfig.RequiredForOnline = "yes";
  };

  users.users.root.initialPassword = "nixos";
  services.openssh.enable = true;
  services.openssh.settings.PermitRootLogin = "yes";

  # ===== Network debug log — written to SD card, readable by mounting on host =====
  systemd.services.net-debug = {
    enable = true;
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-networkd.service" "network.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "net-debug" ''
        exec > /net-debug.txt 2>&1
        echo "=== ip link ==="
        ${pkgs.iproute2}/bin/ip link show
        echo "=== ip addr ==="
        ${pkgs.iproute2}/bin/ip addr show
        echo "=== ip route ==="
        ${pkgs.iproute2}/bin/ip route show
        echo "=== networkd status ==="
        ${pkgs.systemd}/bin/networkctl status || true
        echo "=== dmesg eth/phy/stmmac ==="
        ${pkgs.util-linux}/bin/dmesg | grep -iE 'eth|phy|stmmac|dwmac|meson|rtl|link' || true
        echo "=== lsmod ==="
        ${pkgs.kmod}/bin/lsmod
      '';
    };
  };

  # ===== Print IP config after network comes up =====
  systemd.services.print-ip = {
    enable = true;
    after = [
      "network-online.target"
      "systemd-networkd.service"
    ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.writeShellScript "print-ip" ''
        echo "=== Network Configuration ==="
        echo
        ${pkgs.iproute2}/bin/ip addr show
        ${pkgs.iproute2}/bin/ip -6 addr show || true
        echo
        ${pkgs.iproute2}/bin/ip route show
        echo
        echo "=== All IP Addresses ==="
        for iface in $(${pkgs.iproute2}/bin/ip link show type ether | ${pkgs.gnugrep}/bin/grep -oP '^\d+: \K\w+'); do
          echo "$iface:"
          ${pkgs.iproute2}/bin/ip -4 addr show dev $iface
        done
        echo "==========================="
      ''}";
    };
  };

  # ===== USB keyboard workaround =====
  # The cheapino keyboard (QMK) briefly disconnects during its own init,
  # causing a connect-debounce failure on usb1-port2 at ~4.5s boot.
  # Rebinding the dwc3 controller after 8s (keyboard is stable by then)
  # re-enumerates all USB devices cleanly.
  systemd.services.usb-rebind = {
    description = "Rebind dwc3 USB controller to recover keyboard after debounce failure";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-udevd.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "usb-rebind" ''
        sleep 8
        echo ffe09000.usb > /sys/bus/platform/drivers/dwc3-meson-g12a/unbind
        sleep 0.5
        echo ffe09000.usb > /sys/bus/platform/drivers/dwc3-meson-g12a/bind
      '';
    };
  };

  # ===== Local console login =====
  # HDMI display login via agetty on tty1
  systemd.services."getty@tty1" = {
    enable = true;
  };

  # Serial console at 115200 baud on ttyAML0 (Amlogic meson_uart driver)
  systemd.services."getty@ttyAML0" = {
    enable = true;
    serviceConfig.ExecStart = lib.mkForce [
      "" # clear upstream default
      "${pkgs.util-linux}/bin/agetty --login-program ${pkgs.shadow}/bin/login 115200 ttyAML0 vt102"
    ];
  };

  # ===== Display console parameters on login screen =====
  environment.etc."issue".text = ''
    ========================================
    Odroid HC4  |  NixOS
    Serial:   ttyAML0  115200 baud  8N1
    Display:  tty1            (HDMI)
    Network:  192.168.12.120 + DHCP
    ========================================
  '';

  # ===== Packages =====
  # Note: unison (OCaml) cannot be cross-compiled x86_64→aarch64; install natively on device:
  #   nix --extra-experimental-features "nix-command flakes" profile install nixpkgs#unison
  environment.systemPackages = with pkgs; [
    mdadm
    cryptsetup
    e2fsprogs
    mc
  ];

  # ===== Timezone =====
  time.timeZone = "UTC";
}
