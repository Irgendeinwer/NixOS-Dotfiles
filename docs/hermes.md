# Hermes Agent, Private Matrix Homeserver, and Ubuntu 26.04 Sandbox

`junixsrv` runs an always-on **Hermes Agent** gateway (`modules/services/hermes.nix`)
paired with a private non-federated **Continuwuity** Matrix homeserver
(`modules/services/matrix.nix`) and an isolated sibling **Ubuntu 26.04.1 LTS
(`resolute`)** `systemd-nspawn` execution container (`hermes-box`) on the
Debian 12 host.

## Architecture

- **`Continuwuity` + self-hosted `Cinny` (`https://matrix.junixsrv.internal`, `127.0.0.1:6167`):**
  Lightweight Rust + RocksDB Matrix homeserver (~30–50 MB RAM) behind `junixsrv`'s
  TLS reverse proxy, with the static **Cinny** web client served same-origin at
  `/` (plus `/chat/` on the default `:443` portal virtual host for mobile PWAs
  over raw Tailscale IP) and CORS + `Access-Control-Allow-Private-Network: true`
  headers on `/.well-known/matrix/client` and `/_matrix/`. Federation, open
  registration, and external key-server lookups remain disabled
  (`allow_federation = false`, `allow_registration = false`,
  `trusted_servers = []`).
- **`Hermes Agent` (`services.hermes-agent`, `/var/lib/hermes/.hermes`):**
  Upstream `NousResearch/hermes-agent` (`minimal` + `matrix` E2EE extras) running
  on `junixsrv` with `MATRIX_E2EE_MODE=required` (storing Olm/Megolm keys under
  `/var/lib/hermes/.hermes/platforms/matrix/store/` and saving any bootstrapped
  recovery key once at `/var/lib/hermes/.hermes/platforms/matrix/recovery-key.txt`).
  Connects over loopback (`http://127.0.0.1:6167`) as `@hermes:junixsrv.internal`
  and responds exclusively to `MATRIX_ALLOWED_USERS=@irgendeinwer:junixsrv.internal`.
- **Quota-aware LiteLLM routing (`http://127.0.0.1:4000/v1`):**
  - **Primary agent turns:** `gemini-helium` (`x-litellm-session-id` sticky
    prompt-cache affinity across the 10 pooled Google AI Studio keys; also
    aliased as `gemini-flash`; check exact per-project RPD in AI Studio).
  - **Overflow fallback:** `gemini-4-hydrogen` (20 RPD/key = 200 RPD across
    10 keys) when primary RPD is exhausted.
  - **All 14 `auxiliary.*` tasks** (`compression`, `title_generation`,
    `approval`, `curator`, `background_review`, `vision`, `mcp`, etc.): pinned to
    `gemini-flash-lite` (`gemini-3.5-flash-lite`, 500 RPD/key = 5,000 RPD
    across 10 keys) so background housekeeping never burns primary reasoning
    quota.
- **Unlimited private search + clean page extraction:**
  - `web_search` → local loopback **SearXNG** JSON engine (`127.0.0.1:8888`,
    unlimited queries, zero external search API keys).
  - `web_extract` → **Tavily** (`TAVILY_API_KEY` injected via `sops.templates`
    from `secrets/ai.yaml`), with external keyless search/extract fallback
    disabled by default (`custom.services.hermes.web.keylessFallback = false`) so
    transient errors never silently leak queries or URLs.
- **Sibling Ubuntu 26.04.1 LTS (`resolute`) sandbox (`hermes-box`):**
  Hermes's `terminal` and file tools run over persistent multiplexed SSH
  (`hermes@hermes-box.local`, `/home/hermes/workspace`) inside a dedicated
  sibling `systemd-nspawn` container backed by either a dedicated ext4
  partition mounted at `/var/lib/machines/hermes-box` or a sparse 32 GiB ext4
  loopback image (`/var/lib/machines/hermes-box.raw`), unprivileged user
  namespaces (`PrivateUsers=pick`), and hard cgroup v2 limits (`CPUQuota=200%`,
  `MemoryHigh=4G`, `MemoryMax=6G`, `TasksMax=2048`). `hermes-box` holds zero
  SOPS keys, zero host mounts, and zero `junixsrv` service credentials while
  giving Hermes standard FHS glibc compatibility (`sudo apt`, `uv`, `pip`, `npm`,
  `build-essential`, `git`). *(Because `junixsrv` uses `MACVLAN` on the Debian
  host and Linux `macvlan` isolates the parent host from `macvlan` guests,
  `hermes-box` shares the LAN `MACVLAN` bridge so `junixsrv` can reach
  `hermes-box.local` directly; treat `hermes-box` as LAN-adjacent rather than
  network-airgapped.)*

## Server bootstrap (`junixsrv` + Debian 12 host)

### 1. Add `hermes_env` to `secrets/junixsrv.yaml`

Ensure `secrets/ai.yaml` is rekeyed for `&host_junixsrv` (`sops updatekeys
secrets/ai.yaml`) and store a random Matrix password for `@hermes:junixsrv.internal`
in `secrets/junixsrv.yaml`:

```bash
cd ~/dotfiles
nix shell nixpkgs#openssl nixpkgs#python3 -c bash -euo pipefail <<'EOF'
tmp="$(mktemp -d)"
trap 'shred -u "$tmp"/* 2>/dev/null || rm -f "$tmp"/*; rmdir "$tmp"' EXIT
chmod 0700 "$tmp"

bot_pw="$(openssl rand -base64 32 | tr -dc 'A-Za-z0-9' | head -c 32)"
printf 'MATRIX_PASSWORD=%s\n' "$bot_pw" > "$tmp/hermes.env"

json_val="$(python3 -c 'import json, sys; print(json.dumps(sys.stdin.read()))' < "$tmp/hermes.env")"
sops set secrets/junixsrv.yaml '["hermes_env"]' "$json_val"
EOF

git add secrets/junixsrv.yaml
git commit -m "chore(secrets): add hermes_env for junixsrv"
git push
```

Also ensure `junixsrv`'s wildcard TLS certificate includes
`DNS:*.junixsrv.internal` and `IP:100.110.103.47` (already covered if generated
with `docs/portal.md`).

### 2. Deploy `junixsrv`

Rebuild `junixsrv` so `continuwuity.service`, `searx.service`, and
`hermes-agent.service` start and generate `/var/lib/hermes/.ssh/id_hermes_box`:

```bash
nh os switch ~/dotfiles -H junixsrv --target-host root@junixsrv.local
```

### 3. Create `@irgendeinwer` and `@hermes` accounts in Continuwuity

Open registration remains disabled at all times. NixOS's `conduwuit` wrapper
already passes `--config <continuwuity.toml>`; run all account commands in one
shot ending with `--execute "server shutdown"`:

```bash
ssh -t root@junixsrv.local 'exec bash -euo pipefail -c '\''
  bot_pw="$(sed -n "s/^MATRIX_PASSWORD=//p" /run/secrets/hermes_env)"
  read -rsp "Choose Matrix password for @irgendeinwer:junixsrv.internal (no spaces/quotes): " user_pw
  echo
  sq="$(printf "\\047")"
  if [[ -z "$user_pw" || "$user_pw" =~ [[:space:]\"\\] || "$user_pw" == *"$sq"* ]]; then
    echo "error: password must be non-empty and contain no whitespace, quotes, or backslashes" >&2
    exit 1
  fi
  trap "systemctl start continuwuity.service" EXIT
  systemctl stop continuwuity.service
  sudo -Hu continuwuity conduwuit \
    --execute "users create irgendeinwer $user_pw" \
    --execute "users create hermes $bot_pw" \
    --execute "server shutdown"
  trap - EXIT
  systemctl start continuwuity.service
  systemctl restart hermes-agent.service
'\'''
```

### 4. Provision `hermes-box` on the Debian 12 `nspawn` host

If `/var/lib/machines` itself sits on Debian's OS drive while a dedicated data
disk holds `/var/lib/machines/junixsrv`, mount a dedicated `ext4` partition (e.g.
32 GiB) at `/var/lib/machines/hermes-box` first — `provision-hermes-box.sh`
auto-detects the mountpoint and bootstraps directly into it (otherwise it falls
back to a 32 GiB sparse image at `/var/lib/machines/hermes-box.raw`).

Copy `scripts/provision-hermes-box.sh` to the Debian 12 host that runs
`junixsrv` and execute it as `root` (it verifies Ubuntu's archive GPG key,
auto-detects `MACVLAN=` from `/etc/systemd/nspawn/junixsrv.nspawn`, installs
`id_hermes_box.pub`, and pins `hermes-box.local`'s SSH host key into
`junixsrv`'s `/var/lib/hermes/.ssh/known_hosts`):

```bash
scp scripts/provision-hermes-box.sh root@<debian-host>:/root/
ssh root@<debian-host> 'bash /root/provision-hermes-box.sh'
```

Verify SSH sandbox connectivity from inside `junixsrv`:

```bash
ssh root@junixsrv.local \
  'sudo -Hu hermes ssh -i /var/lib/hermes/.ssh/id_hermes_box hermes@hermes-box.local "uname -a && pwd && uv --version"'
```

## Connecting Matrix clients (Cinny Web, Element, Mobile)

- **Self-hosted Cinny web client (`https://matrix.junixsrv.internal/`):**
  Served directly by Nginx on the Matrix virtual host alongside `/_matrix/` and
  `/.well-known/matrix/client` (same-origin, zero extra daemon RAM, pre-configured
  for `matrix.junixsrv.internal`). Open `https://matrix.junixsrv.internal/` (or
  click the **Matrix** card on the `junixsrv` portal), sign in as `irgendeinwer`,
  and start a direct chat with `@hermes:junixsrv.internal`.
- **Desktop native clients (`Element Desktop` / `FluffyChat`):**
  `element-desktop` is installed via `custom.desktop.messaging.enable = true` and
  automatically trusts `assets/junix-ca.pem`. Choose **Sign in → Edit
  homeserver** and enter `https://matrix.junixsrv.internal`. External web clients
  are also supported via CORS + `Access-Control-Allow-Private-Network: true`
  headers on `/.well-known/matrix/client` and `/_matrix/`.
- **Android (`MobileF6` over Tailscale):**
  Install `assets/junix-ca.pem` in Android *Settings → Security → Encryption &
  credentials → Install a certificate → CA certificate*:
  - **Cinny mobile PWA (no split-DNS or extra ACL ports needed):** Open
    `https://100.110.103.47/chat/` (or tap the **Matrix** card on
    `https://100.110.103.47/`) in Chrome or Firefox (in Firefox Android: enable
    *Secret Settings → Use third party CA certificates*), sign in with username
    `irgendeinwer`, and tap **Add to Home screen / Install app**.
  - **Native Element Classic:** Set the custom homeserver URL to
    `https://100.110.103.47` (`/.well-known/matrix/client` and `/_matrix/` are
    also served directly on `:443`). *(Prefer **Element Classic** or the Cinny
    PWA on Android if **Element X**/`rustls` or Flutter/`BoringSSL` ignores
    user-installed Android CA certificates.)*

## Host CLI & diagnostics (`junixsrv`)

Your `irgendeinwer` account on `junixsrv` is in the `hermes` group with
`HERMES_HOME=/var/lib/hermes/.hermes` pre-exported (`UMask=0007`), so read-only
inspection works directly as `irgendeinwer`, while interactive TUI turns run as
`hermes` so OpenSSH can read `/var/lib/hermes/.ssh/id_hermes_box` (`0600`):

```bash
# Gateway health & active sessions (as irgendeinwer):
hermes status
hermes sessions list

# Interactive terminal UI sharing state + SSH key with Matrix:
sudo -Hu hermes hermes --tui

# Verify loopback SearXNG JSON metasearch:
curl -fsS 'http://127.0.0.1:8888/search?q=nixos&format=json' | jq '.results[:2]'

# Follow gateway & Matrix logs:
journalctl -u hermes-agent -u continuwuity -f
```
