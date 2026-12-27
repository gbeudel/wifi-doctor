# wifi-doctor

A small terminal app for macOS that finds out **where** a Wi-Fi problem is: the radio link, the local network, the internet uplink, DNS or a login page. It needs no sudo and no dependencies.

```sh
git clone https://github.com/gitglennoo/wifi-doctor.git
cd wifi-doctor
./install.sh           # builds it and links it into ~/.local/bin; needs only the Xcode command line tools
wifi-doctor            # live dashboard, at least 72×24
```

Keep the cloned folder: the program runs from there. Later:

```sh
wifi-doctor --update   # get the latest version and rebuild
wifi-doctor --version  # which commit you are running
```

An update that can't be downloaded or built leaves the version you have in place.

## Dashboard

- **Overview:** signal, connection checks, live signal and latency charts, and a diagnosis.
- **Channels:** nearby networks per channel, to spot congestion. Press `p` to see their names, and the access points of your own network with their signal, so you can tell whether your Mac is on the nearest one.
- **Log:** disconnects, channel changes, outages, lost packets and latency spikes, with times.
- **Map:** follows the route to a server far away and shows it travelling over a world map.
- **Walk:** walk through the building and find the rooms where your Mac holds on to a distant access point, or where none is close enough.

| Key | Action |
|---|---|
| `tab`, `←` `→`, `1`-`5` | switch view |
| `r` | rerun the checks. IP, DNS and web also run every minute, and everything runs when the connection changes |
| `s` | scan channels |
| `p` | on the Channels and Walk tabs: ask macOS for permission to see network names |
| `↑` `↓`, `j` `k`, page up/down | scroll |
| `q`, `ctrl-c` | quit |

On the map:

| Key | Action |
|---|---|
| `n` | next destination: Japan, Australia, South Africa, Brazil, California, New Zealand |
| `t` | type a host name or address to trace |
| `r` | trace again |
| `z` | zoom in on the route or back out |

On a walk:

| Key | Action |
|---|---|
| `w` | start or stop. The results stay on the screen |
| `m` | measure this room: type its name, press enter and stay until the result appears, about 15 seconds |

Your own signal is live. The other access points are updated about every 13 seconds, because macOS repeats old scan results when asked sooner.

## Without the dashboard

```sh
wifi-doctor --once       # every check once, as a report
wifi-doctor --scan       # the same, plus networks per channel
wifi-doctor --json       # the same as --once, as JSON
wifi-doctor --watch      # signal, rate and channel once a second
wifi-doctor --trace      # the route to Japan, with the map
wifi-doctor --trace X    # the route to host X, or to "South Africa", Brazil, …
```

The first three exit with code 2 if something is broken, otherwise 0. `--trace` exits with 2 if the destination didn't answer. When output is piped, plain `wifi-doctor` acts like `--once`.

## How it decides

It works outwards from the radio and reports the first broken layer, not the failures that layer causes.

| Check | Flagged when |
|---|---|
| Signal | fair below -67 dBm, weak below -75 dBm |
| SNR | below 25 dB, failing below 15 dB |
| Router ping | 2 or more packets lost and over 2%, median over 20 ms, or jitter over 10 ms, unless the internet ping is clean: the Wi-Fi is the problem. Loss counts only if internet pings get lost too, because many routers limit how much ping they answer |
| Internet ping (1.1.1.1) | same loss rule, median over 80 ms, or jitter over 20 ms. If the router is fine, the problem is upstream |
| DNS | uncached lookup over 300 ms, or a server that doesn't answer |
| Web | `captive.apple.com` returns something other than Apple's page: a login page |
| IPv6 | the network hands out public IPv6 addresses, but no IPv6 connection can be made. No IPv6 at all is fine |
| MTU | large packets vanish without the error message that senders rely on. A smaller limit that is reported properly, such as 1492 on many fibre lines, is fine |
| Access point (after a scan) | your signal is below -67 dBm, while another access point of the same network is at least 12 dB stronger on the same or a higher band |
| Channel (after a scan) | 3 or more networks above -70 dBm on your channel that don't come from your own access point |

Pings always go out over Wi-Fi, even when a VPN or Ethernet holds the default route. DNS and web checks follow the default route. Jitter is how much slower the slowest tenth of the replies is than the median. The dashboard judges ping over the last 60 seconds and ignores pings sent during a scan.

## How the map works

Opening the map runs a traceroute. Each router is placed by the first of these that gives an answer:

1. A city code in the router's own name, such as `nwrknj` for Newark.
2. The location estimate of [RIPE IPmap](https://ipmap.ripe.net), if it is confident enough.
3. The country at the end of the name, shown with a `~`.

A location is dropped when the reply came back faster than light in fibre could travel there. The start of the route is the city of your Mac's time zone. Lines between cities are the shortest path over the globe, not the real cables.

**What leaves your Mac:** a trace sends packets to the destination, looks up router names in DNS, and sends the public addresses of routers without a recognisable name to RIPE. The first of those routers usually belongs to your own provider. Private addresses are never sent. Nothing is traced until you open the map or use `--trace`.

## Limits

- Routes are traced over IPv4, and follow the default route, so through a VPN if one is on.
- Large sites answer from a data centre near you, so tracing them rarely leaves the country.
- macOS hides network names from programs without location permission, because the networks around you give away where you are. Press `p` on the Channels tab to ask for it. wifi-doctor never reads your position. macOS gives names only to an app it started itself, so a small helper, `network-names.app`, gets them. It is rebuilt only when its own code changes, and then macOS asks again.
- Access points need the same permission as names. A switch to another one on the same channel is noticed within a minute.
- Wi-Fi doesn't tell a client the IP address of its access point, only the hardware address of the radio. wifi-doctor looks for a device with the same or nearly the same hardware address among those your Mac has recently spoken to. `~` marks such a likely match. There is none if the access point is managed on another network, as is common in offices. On macOS 27 the system gave wifi-doctor an empty list of those devices when tested, so there you see only the hardware address.

## Code

`Sources/Model.swift` holds the thresholds and diagnosis rules, `Probes.swift` the measurements, `Monitor.swift` the live collection, `Names.swift` the network names, `AccessPoints.swift` the access points, `Walk.swift` the walk, `PathChecks.swift` the IPv6 and MTU checks, `Trace.swift` and `Geo.swift` the route and where its routers are, `Dashboard.swift`, `Map.swift` and `Terminal.swift` the screen, `Report.swift` the plain outputs. `./build.sh` builds without installing. `Helper/` is the app that may see network names. Run `./test.sh` for the tests, or `./test.sh --show` to see the dashboard on a few broken networks. The coastline in `Coastline.swift` is made by `Tools/coastline.py` from [Natural Earth](https://www.naturalearthdata.com) data, which is in the public domain.
