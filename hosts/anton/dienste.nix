{ config, pkgs, unstable, ... }:
{
  # Signierdienst der Apps (Repo real-life-org/wot-release, privat).
  #
  # Der Dienst selbst sind Docker-Container (Compose-Datei im Repo); dieser
  # Runner stoesst sie nur an. Er haengt ausschliesslich am privaten Repo:
  # an einem oeffentlichen koennte ein Fork-PR Code auf der Maschine
  # ausfuehren, auf der der F-Droid-Schluessel liegt. Die App-Repos schicken
  # nur ein repository_dispatch.
  #
  # Unter Ubuntu lief der Runner als Nutzerdienst von anton, aus einem
  # heruntergeladenen Archiv. Hier kommt er aus nixpkgs, mit eigenem
  # Systemnutzer. Wer Docker bedienen darf, ist faktisch root; der eigene
  # Nutzer trennt also nicht die Rechte, aber die Herkunft in Logs und
  # Prozessliste.
  users.users.wot-release = {
    isSystemUser = true;
    group = "wot-release";
    extraGroups = [ "docker" ];
  };
  users.groups.wot-release = { };

  services.github-runners.wot-release = {
    enable = true;
    # GitHub weist Runner unter einer Mindestversion ab (seit Februar 2026);
    # nixos-24.11 hat 2.325, abgewiesen mit 404. Deshalb aus nixos-unstable.
    # Das Modul schaltet das Selbst-Update ab: spaetestens 30 Tage nach jeder
    # neuen Runner-Version muss der Eingang nixpkgs-unstable in flake.lock
    # angehoben werden (nix flake update nixpkgs-unstable), sonst bekommt der
    # Runner keine Jobs mehr.
    package = unstable.github-runner;
    url = "https://github.com/real-life-org/wot-release";
    # Registrierungs-Token (eine Stunde gueltig), von Hand abgelegt:
    #   gh api -X POST repos/real-life-org/wot-release/actions/runners/registration-token --jq .token
    # Die Datei MUSS liegen bleiben: das Modul vergleicht sie bei jedem Start
    # mit seiner gespeicherten Kopie. Fehlt sie oder ist sie anders, gilt das
    # als neue Konfiguration, der Zustand wird geloescht und neu registriert
    # (mit einem abgelaufenen Token schlaegt das fehl).
    tokenFile = "/var/lib/secrets/wot-release-runner.token";
    name = "strato-neu";
    replace = true;            # der alte Eintrag gleichen Namens ist mit Ubuntu verschwunden
    extraLabels = [ "wot-release" ];
    user = "wot-release";
    group = "wot-release";

    extraPackages = with pkgs; [ docker gnugrep gnused findutils ];

    # Das Signer-Image ist privat: Anmeldung bei ghcr.io (klassisches Token,
    # read:packages) liegt in dieser config.json, lesbar nur fuer wot-release.
    extraEnvironment.DOCKER_CONFIG = "/var/lib/wot-release-docker";

    serviceOverrides = {
      # PrivateUsers bildet die docker-Gruppe nicht ab; ohne sie kein Zugriff
      # auf /run/docker.sock.
      PrivateUsers = false;
    };
  };

  systemd.tmpfiles.rules = [
    "d /var/lib/secrets 0700 root root -"
    "d /var/lib/wot-release-docker 0700 wot-release wot-release -"
    # Lesbar fuer alle: Caddy haengt das Verzeichnis nur lesend ein.
    "d /srv/artifacts 0755 artifacts artifacts -"
  ];

  # Spiegel der Claude-Artefakte (Anton, 26.11.2026): Jede Seite, die
  # Anton ueber Claude veroeffentlicht, kommt per rsync hierher und wird
  # von Caddy statisch ausgeliefert. Der Schluessel liegt ohne Passphrase
  # auf Antons Laptop (ein Hook hat keinen Finger), darf deshalb nur
  # schreiben, nur in /srv/artifacts und nichts loeschen; -munge entschaerft
  # hochgeladene Symlinks, damit nichts ausserhalb ausgeliefert wird. Eigener
  # Nutzer ohne docker-Gruppe: ein gestohlener Schluessel legt Dateien ab,
  # mehr nicht.
  users.users.artifacts = {
    isSystemUser = true;
    group = "artifacts";
    # Das Home ist NICHT das Upload-Ziel. Laege es in /srv/artifacts, koennte
    # der Schluessel dort .bashrc oder .ssh/rc ablegen, und sshd bzw. Bash
    # werteten sie vor dem erzwungenen Kommando aus (rrsync(1), "Bash
    # security issue"). /var/empty gehoert root und ist fuer artifacts
    # nicht beschreibbar.
    home = "/var/empty";
    createHome = false;
    # sshd startet das erzwungene Kommando ueber die Login-Shell; mit
    # nologin (Vorgabe fuer Systemnutzer) liefe nichts.
    useDefaultShell = true;
    openssh.authorizedKeys.keys = [
      # restrict schaltet alles ab, was nicht ausdruecklich erlaubt ist,
      # auch ~/.ssh/rc (no-user-rc).
      "restrict,command=\"/etc/ssh/rsync-artifacts.sh\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBAQjwrkW7rO2r/Cr7csvirFr//em9w6McR6K0nGN8Yw artifact-mirror"
    ];
  };
  users.groups.artifacts = { };

  environment.etc."ssh/rsync-artifacts.sh" = {
    mode = "0755";
    text = ''
      #!/bin/sh
      case "$SSH_ORIGINAL_COMMAND" in
          "rsync --server --sender "*)
              echo "Nur schreiben erlaubt."
              exit 1
              ;;
          "rsync --server "*)
              exec ${pkgs.rrsync}/bin/rrsync -wo -no-del -munge /srv/artifacts
              ;;
          *)
              echo "Nur rsync erlaubt: rsync seite.html artifacts@<host>:"
              exit 1
              ;;
      esac
    '';
  };

  # Test-Ansicht der Duernauer Webseiten (Anton, 12.12.2026): Die CI von
  # git.labs.ooo/duernau/webseiten baut die Seiten und legt sie per rsync
  # hier ab; Caddy liefert sie statisch aus. Gleiches Muster wie beim
  # Artefakt-Spiegel: eigener Nutzer ohne docker-Gruppe, Schluessel darf nur
  # schreiben und nur in /srv/duernau. Loeschen ist hier erlaubt, damit
  # entfernte Seiten auch aus der Test-Ansicht verschwinden. Der private
  # Schluessel liegt als CI-Variable auf dem fremden GitLab; mehr als diese
  # Test-Ansicht zu ueberschreiben kann er nicht.
  #
  # Speichergrenze: /srv/duernau ist ein eigenes ext4-Dateisystem in einer
  # Abbild-Datei von 1 GiB. Ein zu grosser oder fehlerhafter Build laeuft
  # dort voll (Daten wie Dateianzahl) und nimmt den uebrigen Diensten auf
  # dem gemeinsamen Wurzeldateisystem nichts weg. Die Datei ist duenn
  # angelegt und belegt nur, was hochgeladen wurde.
  # Schlaegt das Einhaengen fehl (nofail), bleibt nur der leere
  # Einhaengepunkt: er gehoert root, bewusst ohne tmpfiles-Regel, und das
  # Upload-Skript lehnt dann zusaetzlich ab. Beschreibbar fuer duernau ist
  # allein das Wurzelverzeichnis im Abbild (root_owner unten).
  systemd.services.duernau-abbild = {
    description = "Begrenztes Dateisystem fuer /srv/duernau anlegen";
    before = [ "srv-duernau.mount" ];
    unitConfig.ConditionPathExists = "!/var/lib/duernau.img";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [ pkgs.coreutils pkgs.e2fsprogs ];
    # root_owner: das Wurzelverzeichnis des neuen Dateisystems gehoert gleich
    # dem Upload-Nutzer. Erst unter anderem Namen bauen, dann umbenennen,
    # damit ein abgebrochener Lauf kein halbes Abbild hinterlaesst.
    script = ''
      truncate -s 1G /var/lib/duernau.img.neu
      mkfs.ext4 -q -L duernau \
        -E root_owner=$(id -u duernau):$(id -g duernau) /var/lib/duernau.img.neu
      mv /var/lib/duernau.img.neu /var/lib/duernau.img
    '';
  };

  fileSystems."/srv/duernau" = {
    device = "/var/lib/duernau.img";
    fsType = "ext4";
    # nofail: fehlt das Abbild, startet der Host trotzdem.
    options = [
      "loop"
      "nofail"
      "nosuid"
      "nodev"
      "noexec"
      "x-systemd.requires=duernau-abbild.service"
      "x-systemd.after=duernau-abbild.service"
    ];
  };

  # Caddy haengt /srv/duernau in seinen Container ein. Startete Docker vor
  # dem Einhaengen, saehe der Container das leere Verzeichnis darunter.
  # Nur Reihenfolge und Wunsch, keine harte Abhaengigkeit: ein kaputtes
  # Abbild darf Docker nicht am Start hindern.
  systemd.services.docker = {
    after = [ "srv-duernau.mount" ];
    wants = [ "srv-duernau.mount" ];
  };

  users.users.duernau = {
    isSystemUser = true;
    group = "duernau";
    home = "/var/empty";
    createHome = false;
    useDefaultShell = true;
    openssh.authorizedKeys.keys = [
      "restrict,command=\"/etc/ssh/rsync-duernau.sh\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICxJDnn7F3hTy1dQh2eXPqAtw9KR1qdpI4zbc+JFB6D/ duernau-webseiten-ci"
    ];
  };
  users.groups.duernau = { };

  environment.etc."ssh/rsync-duernau.sh" = {
    mode = "0755";
    text = ''
      #!/bin/sh
      case "$SSH_ORIGINAL_COMMAND" in
          "rsync --server --sender "*)
              echo "Nur schreiben erlaubt."
              exit 1
              ;;
          "rsync --server "*)
              # Ohne eingehaengtes Abbild laege das Ziel auf dem gemeinsamen
              # Wurzeldateisystem, ohne Speichergrenze.
              if ! ${pkgs.util-linux}/bin/mountpoint -q /srv/duernau; then
                  echo "Ziel nicht eingehaengt, Upload abgelehnt."
                  exit 1
              fi
              exec ${pkgs.rrsync}/bin/rrsync -wo -munge /srv/duernau
              ;;
          *)
              echo "Nur rsync erlaubt."
              exit 1
              ;;
      esac
    '';
  };
}
