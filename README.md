# DIY Game Server V3

Commands and configs from my video: a self-hosted game server panel ([Pelican](https://pelican.dev)) on a Proxmox VM at home, exposed through [Pangolin](https://docs.pangolin.net) on a free Oracle Cloud VM, connected with WireGuard. No port forwarding at home.

> **Disclaimer:** I'm not affiliated with, sponsored by or endorsed by the Pelican or Pangolin projects or their teams. This is just the setup I use myself. Check the official documentation for the latest instructions, and use this guide at your own risk. Pelican, Pangolin, Proxmox, Oracle Cloud, Cloudflare, WireGuard and all other product names and logos belong to their respective owners.

![Architecture](architecture.png)

## Contents

1. [Placeholders](#placeholders)
2. [Proxmox VM](#1-proxmox-vm)
3. [Oracle VM](#2-oracle-vm)
4. [Oracle firewall and Pangolin](#3-oracle-firewall-and-pangolin)
5. [Cloudflare DNS](#4-cloudflare-dns)
6. [WireGuard site](#5-wireguard-site)
7. [Pelican Panel](#6-pelican-panel)
8. [Wings](#7-wings)
9. [SFTP and game ports](#8-sftp-and-game-ports)
10. [Troubleshooting](#troubleshooting)

## Placeholders

| Placeholder | Meaning |
| --- | --- |
| `<ORACLE_IP>` | Oracle VM public IP |
| `pangolin.example.com` | Pangolin dashboard and WireGuard endpoint |
| `panel.example.com` | Pelican Panel |
| `wings.example.com` | Wings API, console, SFTP |
| `mc.example.com` | Address players use |
| `<PEER_IP>` | Pelican VM's tunnel IP: the site config's `Address` |
| `<GERBIL_IP>` | Pangolin's tunnel IP: the site config's `AllowedIPs` |

Commands on the **Pelican VM** use `sudo`. On the **Oracle VM** I work as root: run `sudo su` after every login.

## 1. Proxmox VM

Ubuntu 24.04 server, full VM, CPU type `Default`, Qemu Agent on, OpenSSH server installed. Make sure the network settings for the server set during install are correct.

```bash
sudo apt update && sudo apt -y full-upgrade
sudo apt install -y qemu-guest-agent
sudo systemctl start qemu-guest-agent
resolvectl query cloudflare.com 
```

## 2. Oracle VM

Ubuntu 24.04, shape `VM.Standard.A1.Flex` (1 OCPU / 6 GB should be enough for game traffic; add OCPUs for faster large transfers), your SSH public key. If the public IP ever changes (e.g. you recreate the instance), update the `pangolin` A record; the other records follow.

OCI security list ingress, source `0.0.0.0/0`:

| Protocol | Ports |
| --- | --- |
| TCP | 80, 443, 2022, game ports (e.g. 25565 or 30000) |
| UDP | 51820, 21820 |

```bash
sudo su
apt update && apt -y full-upgrade && reboot
```

## 3. Oracle firewall and Pangolin

Oracle's Ubuntu image rejects everything except SSH. Before installing Docker, add these to `/etc/iptables/rules.v4` above the `-A INPUT -j REJECT --reject-with icmp-host-prohibited` line:

```
-A INPUT -p tcp -m multiport --dports 80,443 -j ACCEPT
-A INPUT -p udp -m multiport --dports 51820,21820 -j ACCEPT
```

```bash
iptables-restore < /etc/iptables/rules.v4
```

**Before installing**, add the Pangolin record in Cloudflare so Let's Encrypt can issue the dashboard certificate:

| Name | Type | Content | Proxy |
| --- | --- | --- | --- |
| `pangolin` | A | `<ORACLE_IP>` | DNS only |

Documentation: [https://docs.pangolin.net/self-host/quick-install](https://docs.pangolin.net/self-host/quick-install)

```bash
curl -fsSL https://static.pangolin.net/get-installer.sh | bash
./installer
```

Answers: As seen in video

Then open `https://pangolin.example.com/auth/initial-setup`. Setup token if needed:

```bash
docker compose logs pangolin
```

## 4. Cloudflare DNS

The `pangolin` A record already exists from step 3. Add the rest, all **DNS only** (grey cloud), before creating the Pangolin resources.

| Name | Type | Target |
| --- | --- | --- |
| `panel` | CNAME | `pangolin.example.com` |
| `wings` | CNAME | `pangolin.example.com` |

## 5. WireGuard site

Pangolin → Sites → Add Site → **Basic WireGuard**. Create it once and copy the config.

```bash
sudo apt install -y wireguard iptables
sudo nano /etc/wireguard/pangolin.conf
sudo chmod 600 /etc/wireguard/pangolin.conf
```

Pangolin's config with three edits: remove `ListenPort`, add `MTU`, add `PostUp`/`PostDown`.

```ini
[Interface]
Address = <PEER_IP>/30
PrivateKey = <from Pangolin>
MTU = 1280
PostUp = iptables -t mangle -A FORWARD -o %i -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu; iptables -t mangle -A FORWARD -i %i -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu
PostDown = iptables -t mangle -D FORWARD -o %i -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu; iptables -t mangle -D FORWARD -i %i -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu

[Peer]
PublicKey = <from Pangolin>
AllowedIPs = <GERBIL_IP>/32
Endpoint = pangolin.example.com:51820
PersistentKeepalive = 5
```

```bash
sudo systemctl enable --now wg-quick@pangolin
sudo wg show pangolin
```

Traffic only flows once the site has its first resource or after a few minutes after creating the site (next step).

## 6. Pelican Panel

Pangolin resource: HTTP, `panel.example.com` → `http://<PEER_IP>:81`, Pangolin auth **off**.

On the Pelican VM:

Documentation: [https://pelican.dev/docs/panel/install/#reverse-proxy-configuration](https://pelican.dev/docs/panel/install/#reverse-proxy-configuration)

```bash
curl -sSL https://get.docker.com/ | CHANNEL=stable sudo sh
sudo mkdir -p /opt/pelican && sudo nano /opt/pelican/compose.yml
```

`/opt/pelican/compose.yml`:

```yaml
services:
  panel:
    image: ghcr.io/pelican/panel:latest
    restart: always
    networks:
      - default
    ports:
      - "81:80"
    extra_hosts:
      - "host.docker.internal:host-gateway"
    volumes:
      - pelican-data:/pelican-data
      - pelican-logs:/var/www/html/storage/logs
      - pelican-plugins:/var/www/html/plugins
    environment:
      XDG_DATA_HOME: /pelican-data
      APP_URL: "https://panel.example.com"
      BEHIND_PROXY: "true"
      TRUSTED_PROXIES: "127.0.0.1,172.20.0.1,<GERBIL_IP>"

volumes:
  pelican-data:
  pelican-logs:
  pelican-plugins:

networks:
  default:
    ipam:
      config:
        - subnet: 172.20.0.0/16
```

```bash
cd /opt/pelican
sudo docker compose up -d
curl -sI http://localhost:81/installer | head -1     # 200 or 302 = ready
```

Keep `APP_KEY` somewhere safe off the server:

```bash
sudo docker compose exec panel grep APP_KEY /pelican-data/.env
```

Then open `https://panel.example.com/installer`.

## 7. Wings

Pangolin resource: HTTP, `wings.example.com` → `http://<PEER_IP>:8080`, Pangolin auth **off**.

```bash
sudo mkdir -p /etc/pelican /var/run/wings
sudo curl -L -o /usr/local/bin/wings "https://github.com/pelican/wings/releases/latest/download/wings_linux_$([[ "$(uname -m)" == "x86_64" ]] && echo "amd64" || echo "arm64")"
sudo chmod u+x /usr/local/bin/wings
```

Panel → Nodes → Create:

| Field | Value |
| --- | --- |
| Domain Name | `wings.example.com` |
| Communicate over SSL | **HTTPS with (reverse) proxy** |
| Connection Port | `443` |
| Listening Port | `8080` |
| SFTP Port | `2022` |

Copy the node's Configuration tab into `/etc/pelican/config.yml` and check `api.host: 0.0.0.0`, `api.port: 8080`, `api.ssl.enabled: false`.

```bash
sudo wings --debug          # Ctrl+C once healthy
```

After setting up the node, adding the configuration file, if the Node is healthy after the debug run do:

Documentation: [https://pelican.dev/docs/wings/install/#daemonizing-using-systemd](https://pelican.dev/docs/wings/install/#daemonizing-using-systemd)

```bash
sudo nano /etc/systemd/system/wings.service
```

```ini
[Unit]
Description=Wings Daemon
After=docker.service
Requires=docker.service
PartOf=docker.service

[Service]
User=root
WorkingDirectory=/etc/pelican
LimitNOFILE=4096
PIDFile=/var/run/wings/daemon.pid
ExecStart=/usr/local/bin/wings
Restart=on-failure
StartLimitInterval=180
StartLimitBurst=30
RestartSec=5s

[Install]
WantedBy=multi-user.target
```

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now wings
```

## 8. SFTP and game ports

Every raw port needs: the OCI ingress rule, the host firewall, a Gerbil port, a Traefik entrypoint, and a Pangolin TCP/UDP resource.

**Host firewall, by hand** (Oracle, as root; Docker is running, so never reload `rules.v4`):

```bash
iptables -L INPUT -n --line-numbers | grep REJECT
iptables -I INPUT <line> -p tcp -m multiport --dports 2022,25565 -j ACCEPT
sed -i '/^-A INPUT -j REJECT/i -A INPUT -p tcp -m multiport --dports 2022,25565 -j ACCEPT' /etc/iptables/rules.v4
```

Pangolin: TCP resources `2022` → `<PEER_IP>:2022` and `25565` → `<PEER_IP>:25565`.

**Traefik entrypoints**, `/opt/pangolin/config/traefik/traefik_config.yml`, under `entryPoints:`

```yaml
  tcp-2022:
    address: ":2022/tcp"
  tcp-25565:
    address: ":25565/tcp"
```

**Gerbil ports**, `/opt/pangolin/docker-compose.yml`, under `gerbil` → `ports:`

```yaml
      - 2022:2022
      - 25565:25565
```

```bash
cd /opt/pangolin && docker compose down && docker compose up -d
```

Panel: allocation IP `0.0.0.0`, alias `Minecraft`, port `25565`.

Cloudflare record:

| Name | Type | Target |
| --- | --- | --- |
| `mc` | CNAME | `pangolin.example.com` |

### Port 30000 and open-port script

Raw TCP doesn't know hostnames, so any name pointing at Oracle reaches the game port. To make only `mc2.example.com` work without typing a port (Minecraft Java), run the server on a non-default port such as `30000` (same steps as above), then add a Cloudflare SRV record:

| Field | Value |
| --- | --- |
| Name | `_minecraft._tcp.mc2` |
| Priority / Weight | `0` / `5` |
| Port | `30000` |
| Target | `pangolin.example.com` |

The [`open-port.sh`](open-port.sh) script adds the port or ports to iptables for you (live and in `rules.v4`):

```bash
chmod +x open-port.sh
./open-port.sh
```

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| `wg-quick`: `Name or service not known` | Wrong DNS on the VM: fix `nameservers` in netplan, `sudo netplan apply` |
| Handshake OK, Gerbil ping says `Required key not available` | The site has no resource yet: create one. Still failing: wait a few minutes. Last resort: delete the site, recreate it once, use the new config |
| VM can't ping `<GERBIL_IP>` | Normal; ping from the Oracle side |
| No certificate, Traefik log says `no valid A records found` | Add the DNS record to Cloudflare, then `docker compose restart traefik` |
| Panel uploads fail | `TRUSTED_PROXIES` is missing `<GERBIL_IP>` |
| Node red, console won't connect | "HTTPS with (reverse) proxy", ports 443/8080, `ssl.enabled: false`, Pangolin auth off |
| Raw port times out | Check OCI rule, iptables, Gerbil port, `tcp-<port>` entrypoint |

To check Gerbil's side of the tunnel (Oracle, as root):

```bash
apt install -y wireguard-tools
nsenter -t $(docker inspect -f '{{.State.Pid}}' gerbil) -n wg show
```

## Sources

- [Pelican: Panel install](https://pelican.dev/docs/panel/install/)
- [Pelican: Wings install](https://pelican.dev/docs/wings/install/)
- [Pangolin: quick install](https://docs.pangolin.net/self-host/quick-install)
- [Pangolin: understanding sites](https://docs.pangolin.net/manage/sites/understanding-sites)
- [Pangolin: TCP/UDP resources](https://docs.pangolin.net/manage/resources/public/raw-resources)
