# wifi-doctor

A small terminal app for macOS that finds out **where** a Wi-Fi problem is: the radio link, the local network, the internet uplink, DNS or a login page. It needs no sudo and no dependencies.

```sh
git clone https://github.com/gbeudel/wifi-doctor.git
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
- **Channels:** nearby networks per channel, to spot congestion.
- **Log:** disconnects, channel changes, outages, lost packets and latency spikes, with times.

| Key | Action |
|---|---|
| `tab`, `←` `→`, `1`-`3` | switch view |
| `r` | rerun the IP, DNS and web checks (also every minute, and when the connection changes) |
| `s` | scan channels |
| `↑` `↓`, `j` `k`, page up/down | scroll |
| `q`, `ctrl-c` | quit |

## Without the dashboard

```sh
wifi-doctor --once       # every check once, as a report
wifi-doctor --scan       # the same, plus networks per channel
wifi-doctor --json       # the same as --once, as JSON
wifi-doctor --watch      # signal, rate and channel once a second
```

The first three exit with code 2 if something is broken, otherwise 0. When output is piped, plain `wifi-doctor` acts like `--once`.

## How it decides

It works outwards from the radio and reports the first broken layer, not the failures that layer causes.

| Check | Flagged when |
|---|---|
| Signal | fair below -67 dBm, weak below -75 dBm |
| SNR | below 25 dB, failing below 15 dB |
| Router ping | 2 or more packets lost and over 2%, median over 20 ms, or jitter over 10 ms, unless the internet ping is clean: the Wi-Fi is the problem |
| Internet ping (1.1.1.1) | same loss rule, median over 80 ms, or jitter over 20 ms. If the router is fine, the problem is upstream |
| DNS | uncached lookup over 300 ms, or a server that doesn't answer |
| Web | `captive.apple.com` returns something other than Apple's page: a login page |
| Channel (after a scan) | 3 or more networks above -70 dBm on your channel that don't come from your own access point |

Pings always go out over Wi-Fi, even when a VPN or Ethernet holds the default route. DNS and web checks follow the default route. Jitter is how much slower the slowest tenth of the replies is than the median. The dashboard judges ping over the last 60 seconds and ignores pings sent during a scan.

## Limits

- macOS hides the network name from command-line tools without location permission.
- Moving between access points on the same channel isn't detected, because macOS hides the AP's address too.

## Code

`Sources/Model.swift` holds the thresholds and diagnosis rules, `Probes.swift` the measurements, `Monitor.swift` the live collection, `Dashboard.swift` and `Terminal.swift` the screen, `Report.swift` the plain outputs. `./build.sh` builds without installing. Run `./test.sh` for the tests, or `./test.sh --show` to see the dashboard on a few broken networks.
