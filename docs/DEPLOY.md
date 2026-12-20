# Deploying the Atrium web app

The web build runs on an iPhone as a Home Screen app. One container, the
Atrium Gateway, serves it and is the only thing that talks to your services.
This guide puts it at `https://atrium.sohamdarekar.dev` with Coolify, then
covers plain Docker behind Traefik. How it works is in [PWA.md](PWA.md).

## What is exposed

Anyone who finds the URL gets the app's files, `/gw/health` and the sign-in
endpoints, and nothing else. Every other `/gw/*` route needs a session, and
a session needs a passkey enrolled with the one-time setup code. The gateway
forwards only to the instances that you registered (scheme, host and port must
match), never to itself, cloud metadata or link-local addresses, and
follows no redirect to anywhere else. Everything it stores is encrypted with
`ATRIUM_DATA_KEY`. You can put it behind a VPN or Cloudflare Access as well
(below), but it does not rely on either.

## Before you start

- A DNS record for `atrium.sohamdarekar.dev` pointing at the server.
- HTTPS. Passkeys and service workers need it, so plain HTTP will not work
  (except on `localhost`).
- The server must be able to reach your services at the URLs you will
  enter in the app. The container uses Docker's default networking, so LAN
  addresses (`http://192.168.1.20:8989`) work when the server is on that
  LAN. For services in other Docker stacks, use their LAN address and
  published port, or attach the Atrium container to their network.
- A data key. Keep a copy outside the server. Without it, nothing the
  gateway stored can be read:

  ```sh
  openssl rand -base64 32
  ```

## Coolify

1. **New resource**: choose your fork's repository, branch, and the
   **Docker Compose** build pack, with compose file `docker-compose.yml`.
2. **Domains**: on the `atrium` service, set
   `https://atrium.sohamdarekar.dev:8080`. The `:8080` tells Coolify the
   container port. Coolify's Traefik gets the certificate and proxies to it.
3. **Environment variables** (see `.env.example` for all of them):

   | Variable | Value |
   | --- | --- |
   | `ATRIUM_PUBLIC_URL` | `https://atrium.sohamdarekar.dev` |
   | `ATRIUM_DATA_KEY` | the key from above |
   | `ATRIUM_TRUSTED_PROXIES` | the subnet of Coolify's proxy network (next paragraph) |

   Behind Traefik, every connection comes from Traefik's address. Set
   `ATRIUM_TRUSTED_PROXIES` to the `coolify` network's subnet so the
   gateway uses the client address that Traefik passes on, for rate limits and
   `ATRIUM_ALLOWED_CIDRS`. To find the subnet:

   ```sh
   docker network inspect coolify -f '{{range .IPAM.Config}}{{.Subnet}}{{end}}'
   ```

   > **Security:** do not set `ATRIUM_ALLOWED_CIDRS` without
   > `ATRIUM_TRUSTED_PROXIES` behind a proxy. The gateway would then judge
   > Traefik's address instead of the client's. If Traefik's address is in
   > an allowed range, everyone is let in. If it is not, everyone is shut
   > out.

4. **Deploy.** The first build compiles the Flutter app and takes several
   minutes. The image uses distroless, runs as non-root and has a health check.
5. **Setup code.** Open the service's logs and find
   `Setup code (single use, enter it in the Atrium app): XXXXX-XXXXX`.
6. On the iPhone, open the URL in Safari, enter the code, and create the
   passkey with Face ID. Then use **Share > Add to Home Screen** and open
   Atrium from there.
7. Add services as you would on Android. To add another device, go to
   **Settings > Gateway and devices > Add a device** on a device that is
   already signed in.

The build uses `BUILDPLATFORM` for the Flutter stage, so with BuildKit
(Coolify's default) an arm64 server builds natively. The legacy builder
falls back to `linux/amd64`.

## Faster deploys without a registry

Coolify rebuilds the image, Flutter included, on every deploy (10 to 15
minutes). To deploy in seconds, build the image on your own machine and
load it on the server over SSH:

```sh
tool/ship_image.sh <ssh-host>     # builds atrium:local and loads it there
```

Then set Coolify's compose location to `/docker-compose.prebuilt.yml`
(same settings, but `image: atrium:local` with `pull_policy: never`) and
redeploy. For an update: pull the new code, run the script again, and
redeploy. The script builds for this machine's CPU; for an arm64 server
from an x86 machine, run it with `PLATFORM=linux/arm64`.

## Plain Docker behind Traefik

```yaml
services:
  atrium:
    build: .
    restart: unless-stopped
    env_file: .env
    environment:
      ATRIUM_DATA_DIR: /data
    volumes:
      - atrium-data:/data
    read_only: true
    cap_drop: [ALL]
    security_opt: [no-new-privileges:true]
    networks: [proxy]
    labels:
      traefik.enable: "true"
      traefik.http.routers.atrium.rule: Host(`atrium.sohamdarekar.dev`)
      traefik.http.routers.atrium.entrypoints: websecure
      traefik.http.routers.atrium.tls.certresolver: letsencrypt
      traefik.http.services.atrium.loadbalancer.server.port: "8080"

networks:
  proxy:
    external: true
volumes:
  atrium-data:
```

Set `ATRIUM_TRUSTED_PROXIES` to the `proxy` network's subnet, as for
Coolify. The gateway already sends HSTS, CSP and the other security
headers, so Traefik needs no header middleware. Do not add one that
rewrites `Content-Security-Policy`.

## Services behind the same proxy, on private names

If your services use names like `https://sonarr.sohamdarekar.dev`, and a
wildcard DNS record points them at this server's own Tailscale address,
the Atrium container cannot connect to them that way. Traffic from the
server to its own tailnet IP does not pass through `tailscale serve`, and
Coolify's proxy listens on 127.0.0.1 only. Coolify's proxy is attached to
Atrium's Docker network, though, so tell the gateway to connect there:

```
ATRIUM_UPSTREAM_OVERRIDES=pulse.sohamdarekar.dev=direct;*.sohamdarekar.dev=coolify-proxy:443
```

Only the socket goes to `coolify-proxy`. TLS and the Host header keep the
service's own name, so the wildcard certificate is validated normally.
`direct` exempts a name on another machine (here `pulse`, on the
EliteDesk), which the gateway reaches over Tailscale as DNS says. A new
`<name>.sohamdarekar.dev` service needs no change: add it in the app
with that URL as its only (external) URL. The override never makes a
name reachable on its own. Only instances you have registered are
forwarded.

### Tailscale `*.ts.net` names

Containers use Docker's DNS (here 1.1.1.1, 8.8.8.8 and the router), not
Tailscale's MagicDNS, so `<node>.<tailnet>.ts.net` is NXDOMAIN inside the
Atrium container and the gateway answers `connect` ("Could not connect").
Map the name to the node's Tailscale address; a rule whose target is a bare
IP address keeps the request's port, so one rule covers every
`tailscale serve` port on that node:

```
ATRIUM_UPSTREAM_OVERRIDES=pulse.sohamdarekar.dev=direct;*.sohamdarekar.dev=coolify-proxy:443;elitedesk-node2.tail2b2da0.ts.net=100.115.104.40
```

TLS (SNI and certificate validation) and the Host header stay on the
ts.net name, so the `tailscale serve` certificate validates normally. The
gateway only uses the rule for registered instances; a non-instance host
that resolves into 100.64.0.0/10 is still refused, and a rule cannot
target link-local or metadata addresses.

The server's own ts.net name (`homelab.tail2b2da0.ts.net`, 100.113.39.24)
does not work from the container at all: connections to its own Tailscale
address are refused (checked 2026-12-20). Give services on this server
their `*.sohamdarekar.dev` name, or a Docker network address, instead.

## Optional layers

- **Only your own networks**: `ATRIUM_ALLOWED_CIDRS=100.64.0.0/10` (your
  tailnet, for example) refuses all other clients, the app files included.
  The Home Screen app then works only when the phone is on Tailscale.
- **An identity proxy instead of passkeys**: with Authelia or Cloudflare
  Access in front, set `ATRIUM_TRUSTED_PROXY_AUTH` to the header carrying the
  user (such as `Remote-User`) and `ATRIUM_TRUSTED_PROXIES` to the proxy's
  addresses. The gateway refuses to start with the first and not the second.
  The header is believed only from those addresses.
- **Fonts**: `ATRIUM_FONT_PROXY=off` stops the gateway fetching Flutter's
  fallback fonts (emoji, other scripts) from Google. Those glyphs then show
  blank.

## Updating

Redeploy. The service worker caches each build under its own name. The next
time the app opens online, it loads the new build and discards the old
cache. Sessions and enrolled devices survive an update.

## Backups

Back up the `atrium-data` volume. It holds devices, instances, the client
certificate and the share inbox, all encrypted. Keep `ATRIUM_DATA_KEY`
somewhere else, because one is useless without the other. Your service
credentials live on the iPhone and in your profile exports, not on the
gateway.

## Lost devices

- **One device lost**: on another signed-in device, go to **Settings >
  Gateway and devices** and remove it. Its sessions end at once. Remove its
  share token too.
- **Every device lost**: stop the container, run the reset, start it again,
  and take the new setup code from the logs. This removes passkeys, sessions
  and share tokens, and keeps instances and the client certificate.

  ```sh
  docker compose stop atrium
  docker compose run --rm atrium --reset-devices
  docker compose start atrium
  ```

  On Coolify, stop the resource, then on the server (the image has no
  shell, so Coolify's terminal cannot run it). Find the volume with
  `docker volume ls | grep atrium-data` and the image with `docker images`:

  ```sh
  docker run --rm -v <volume>:/data -e ATRIUM_DATA_DIR=/data \
    -e ATRIUM_PUBLIC_URL=https://atrium.sohamdarekar.dev \
    -e ATRIUM_DATA_KEY='<key>' <image> --reset-devices
  ```

  If `ATRIUM_SETUP_TOKEN` is still set, it becomes the setup code again.
  Leave it empty to get a fresh random one.

## Checking a deployment

```sh
curl -sI https://atrium.sohamdarekar.dev/ | grep -i -E 'content-security|strict-transport'
curl -s  https://atrium.sohamdarekar.dev/gw/health
curl -s -o /dev/null -w '%{http_code}\n' https://atrium.sohamdarekar.dev/gw/instances   # 401
curl -s -o /dev/null -w '%{http_code}\n' -X POST https://atrium.sohamdarekar.dev/gw/fwd # 401
```
