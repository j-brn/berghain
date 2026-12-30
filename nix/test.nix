{ self, pkgs }:
let
  berghain = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
  page = "${berghain}/share/berghain/native-crypto/index.html";
  secret = "JMal0XJRROOMsMdPqggG2tR56CTkpgN3r47GgUN/WSQ=";
  spoeConfig = pkgs.writeText "berghain-spoe.cfg" ''
    [berghain]
    spoe-agent berghain
        option var-prefix berghain
        option set-on-error error
        timeout processing 500ms
        use-backend berghain_spop
        groups validate challenge

    # The agent reads the arguments by position.
    spoe-message validate
        args frontend=str(default) level=int(1) src=src host=req.hdr(host) cookie=req.cook(__Host-berghain)

    spoe-message challenge
        args frontend=str(default) level=int(1) src=src host=req.hdr(host) method=method body=req.body session=var(txn.session)

    spoe-group validate
        messages validate

    spoe-group challenge
        messages challenge
  '';
  client = pkgs.writers.writePython3Bin "berghain-client" { } ''
    import hashlib
    import itertools
    import json
    import sys
    import urllib.request

    url = "http://localhost/cdn-cgi/challenge-platform/challenge"
    with urllib.request.urlopen(url) as response:
        challenge = json.load(response)
    for solution in itertools.count():
        digest = hashlib.sha256(f"{challenge['r']}{solution}".encode())
        if digest.hexdigest().startswith("0000"):
            break
    body = f"{challenge['r']}-{challenge['s']}-{solution}".encode()
    request = urllib.request.Request(url, data=body)
    with urllib.request.urlopen(request) as response:
        cookie = response.headers["Set-Cookie"]
    if not cookie:
        sys.exit("no cookie for a solved challenge")
    print(cookie.split(";")[0])
  '';
in
pkgs.testers.runNixOSTest {
  name = "berghain";

  nodes.machine = {
    imports = [ self.nixosModules.default ];

    services.berghain = {
      enable = true;
      secretFile = "/var/lib/berghain-test-secret";
      settings.default.levels = [
        {
          type = "pow";
          duration = "1h";
          countdown = 0;
        }
      ];
    };

    specialisation.mistyped.configuration = {
      services.berghain.settings.default.trusted_domains = "example.com";
    };

    systemd.tmpfiles.rules = [
      "f /var/lib/berghain-test-secret 0400 root root - ${secret}"
    ];

    services.haproxy = {
      enable = true;
      config = ''
        global
            # The challenge page has to fit into one buffer.
            tune.bufsize 32768

        defaults
            mode http
            timeout client 10s
            timeout server 10s
            timeout connect 1s

        frontend web
            bind 127.0.0.1:80
            filter spoe engine berghain config ${spoeConfig}
            acl is_challenge path /cdn-cgi/challenge-platform/challenge

            http-request set-var-fmt(txn.session) "bh@%[uuid()]" if is_challenge METH_GET
            http-request wait-for-body time 5s if is_challenge METH_POST
            http-request send-spoe-group berghain challenge if is_challenge
            http-request send-spoe-group berghain validate unless is_challenge
            http-request return status 503 if { var(txn.berghain.error) -m found }
            http-request return status 200 content-type application/json lf-string "%[var(txn.berghain.response)]" hdr Set-Cookie "__Host-berghain=%[var(txn.berghain.token)]; Path=/; Secure; HttpOnly" if is_challenge { var(txn.berghain.token) -m found }
            http-request return status 200 content-type application/json lf-string "%[var(txn.berghain.response)]" if is_challenge METH_GET
            http-request return status 403 if is_challenge
            http-request return status 200 content-type text/plain string "welcome" if { var(txn.berghain.valid) -m bool }
            http-request return status 403 content-type "text/html; charset=utf-8" file ${page}

        backend berghain_spop
            mode spop
            server agent unix@/run/berghain/spop.sock
      '';
    };

    systemd.services.haproxy.serviceConfig.SupplementaryGroups = [ "berghain" ];

    users.users = {
      member = {
        isNormalUser = true;
        extraGroups = [ "berghain" ];
      };
      outsider.isNormalUser = true;
    };

    environment.systemPackages = [
      client
      pkgs.netcat-openbsd
    ];
  };

  testScript = ''
    socket = "/run/berghain/spop.sock"


    def status(cookie=""):
        return machine.succeed(
            f"curl -s -o /tmp/body -w '%{{http_code}}' -H 'Cookie: {cookie}' http://localhost/"
        )


    def main_pid():
        return machine.succeed("systemctl show -P MainPID berghain").strip()


    def agent_answers(cookie):
        machine.wait_until_succeeds(
            f"curl -sf -H 'Cookie: {cookie}' http://localhost/ | grep -x welcome", timeout=60
        )


    machine.wait_for_unit("haproxy.service")
    machine.wait_until_succeeds(f"test -S {socket}")

    with subtest("a visitor without a cookie gets the challenge page"):
        machine.wait_until_succeeds("test $(curl -s -o /dev/null -w '%{http_code}' http://localhost/) = 403")
        assert status() == "403"
        machine.succeed("cmp /tmp/body ${page}")

    with subtest("a solved proof of work earns an accepted cookie"):
        cookie = machine.succeed("berghain-client").strip()
        assert status(cookie) == "200", cookie
        assert status("__Host-berghain=forged") == "403"

    with subtest("only members of the group can connect"):
        machine.succeed(f"runuser -u member -- nc -zU {socket}")
        machine.fail(f"runuser -u outsider -- nc -zU {socket}")
        machine.fail("runuser -u member -- cat /run/berghain/config.yaml")

    with subtest("a restarted agent accepts the cookie"):
        pid = main_pid()
        machine.succeed("timeout 20 systemctl restart berghain")
        assert main_pid() != pid
        agent_answers(cookie)
        machine.fail("journalctl -u berghain | grep -E 'timed out|Failed with result'")

    with subtest("a killed agent comes back"):
        pid = main_pid()
        machine.succeed("systemctl kill -s KILL berghain")
        machine.wait_until_succeeds(
            f"pid=$(systemctl show -P MainPID berghain); test $pid != 0 -a $pid != {pid}"
        )
        agent_answers(cookie)

    with subtest("a socket left behind does not stop the start"):
        machine.succeed("systemctl stop berghain")
        machine.succeed(f"install -d -o berghain -g berghain /run/berghain && touch {socket}")
        machine.succeed("systemctl start berghain")
        agent_answers(cookie)

    with subtest("an error in the settings does not log the secret"):
        machine.execute("/run/current-system/specialisation/mistyped/bin/switch-to-configuration test")
        machine.wait_until_succeeds("journalctl -u berghain | grep 'failed reading config'", timeout=60)
        machine.fail("journalctl -u berghain | grep -F '${secret}'")
  '';
}
