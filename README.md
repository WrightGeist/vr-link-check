# vr-link-check

Investigate PC VR freezes on Windows. Monitor a wired headset during play, record a Steam Link session, or stress-test a wireless connection using a headset browser. It runs locally as a normal user with PowerShell 7. There are no modules to install, services, or bundled executables. PowerShell gives access to Windows events and .NET streaming file readers while keeping the code inspectable.

## Quick start

On Windows, double-click **VR Link Check.cmd** or run this command from the project folder in PowerShell 7.

```powershell
.\vr-link-check.ps1
```

Keep the PowerShell window open. The launcher opens in your default browser. Use a recent version of Edge or Chrome for the audio and video tests. Running `.\vr-link-check.ps1 ui` or `.\vr-link-check.ps1 stress` without additional options opens the same launcher.

Dark mode is on by default. Use **Dark mode** in the header to switch between dark and light. Your PC browser remembers the choice across local ports with a cookie that contains only the theme name. The headset browser and newly saved HTML reports have their own switch.

- **Quick check** tests five speeds in 75 seconds. On a trusted LAN, choose **QR code or 3-digit code**, click **Start quick check**, then **Start sender**. Scan the code on your physical monitor with the headset's scanner, open the link in its browser and select **Start with audio**. No headset IP entry is needed. If you can’t scan, open the displayed PC address in the headset browser, bookmark the keypad and tap the three digits. You can also choose **Enter headset IP address** before starting.
- **Wired VR** monitors a Pimax, Valve Index or another PC headset during play. Connect normally, choose a stop timer if desired, and click **Start wired monitoring**. No pairing, browser in the headset or network setup is needed.
- **Monitor a game** records performance readings as you play through Steam Link. The headset address is optional. Include it to compare headset and router response times. Use **Mark freeze** when you notice a problem and **Finish** to save the recording.
- **Full speed test** spends two minutes at each speed. **Fixed speed test** lets you choose a speed and a duration.
- **PC preview** tries the generated scene in two visible windows without a headset. It checks the software on this PC only.

The summary opens automatically after a session. **Results** also reads earlier stress tests and monitor recordings from the data folder. Bandwidth measures how much data arrived, including extra test traffic. Playback checks the picture and sound separately from bandwidth. An **inconclusive** playback result can mean the headset browser went into the background. Try again with the headset awake. For a game, compare the times of stream resets to freezes you experienced. Removing the headset can also cause resets. **Open recordings folder** gives access to detailed HTML reports and raw measurements.

The launcher is available only on this PC. It uses port 8788 when available and picks a free port otherwise. If the browser doesn't open or you close the tab, open the address printed in PowerShell. Tests use port 8787 by default. Finish any existing session on that port before starting another, or choose a different test port with `.\vr-link-check.ps1 -Port 8790`. Only a headset test opens a receiver on the LAN. Use **End session** to stop a test and **Exit** to close the launcher. Closing the tab alone leaves an active session running. With no session running, the launcher exits after five minutes without browser requests.

All command-line modes below work independently of the launcher.

## Before a race · standalone audio and video stress test

No game, SteamVR, headset app or iperf3 server is needed for this test. Use a recent Chromium browser on the PC. The headset needs a browser with WebRTC audio and video, inbound media statistics and video frame callbacks. Scanner support for local HTTP addresses varies. Use a trusted LAN. The test generates substantial traffic, so run it before playing. For an isolated baseline, exit SteamVR normally and close Steam Link on the headset. You can leave Steam open. The tool checks for vrserver at launch and warns if it is running. It never terminates another app.

1. Use `-Pair` to learn the headset address when it connects. Alternatively, find its IPv4 address in the headset's Wi-Fi settings and replace `-Pair` with `-Headset 192.168.1.42` using the actual address.
2. Run the command in PowerShell 7 from this folder. Open the **PC sender** link on the PC and click **Start sender**. Keep the window visible.
3. Scan the QR code with your headset or open the short PC address in its browser and enter the three-digit code. The keypad submits automatically. Start playback within five minutes of launching the test. Adjust the volume and choose **Start with audio**. Pairing links are unique to each run. Bookmark the root address (for example `http://192.168.1.10:8787/`) before entering the code. The bookmark works until the PC address or port changes.
4. After two seconds of warmup the measurements start automatically. Leave the PC window visible and the headset browser in the foreground. No further interaction is needed. Both pages show the result. Use **End test** or Ctrl+C to stop early.

```powershell
./vr-link-check.ps1 stress -Pair -Mbps 100 -Minutes 3
./vr-link-check.ps1 report --share
```

The default is 75 Mbps for 60 seconds. Choose 5–250 Mbps with `-Mbps` or `-Bitrate`. Use either `-Minutes` or `-Seconds` (minimum 5 seconds). To check the software on one PC, open the two printed addresses in separate visible windows after running the following command.

```powershell
./vr-link-check.ps1 stress -Preview -Mbps 75 -Seconds 15
```

Preview results are labeled separately. They cannot tell you how well the headset's Wi-Fi works.

### Unattended sweep and live dashboard

Use `-Sweep` instead of `-Mbps` to test 50, 100, 150, 200 and 250 Mbps in one session. By default each step lasts two minutes, for ten minutes total. With `-Sweep`, `-Seconds` or `-Minutes` sets the duration **per step**. Use the same pairing steps as for a fixed speed.

```powershell
./vr-link-check.ps1 stress -Pair -Sweep
./vr-link-check.ps1 stress -Pair -Sweep -Seconds 15
```

**Check the wake status before walking away.** Both pages request a screen wake lock when supported. The [Screen Wake Lock API](https://developer.mozilla.org/en-US/docs/Web/API/Screen_Wake_Lock_API) requires a secure context. Browsers usually allow it on PC loopback and block it on plain HTTP LAN addresses. Even an active lock cannot override a headset's removal sensor. On Quest, check [Settings → Power → Auto Sleep](https://developers.meta.com/vr/documentation/unity/unity-lifecycle/). If available, temporarily set the sleep and display delays longer than the run, for example 15 minutes for the 10-minute sweep. Try the 75-second Quick check after taking the headset off. A short pass does not guarantee it will stay awake for ten minutes. Restore the original settings afterward.

The PC dashboard shows the last 60 received samples, the target line, remaining time, each step's bandwidth and playback grades and the latest LAN probe results. Orange bars indicate intervals below 90% of target. One low interval can occur during a passing step. The best rate is the highest step that met the bandwidth threshold.

After a run, open the **Report** path printed in PowerShell (`data/report-*.html`). It includes the per-step grades, ping summaries, last reported wake states, and reasons for an interrupted or failed run. Each step has its own result row in the stress CSV. The dashboard summarizes bandwidth and playback separately. Each requires all steps to pass for a full sweep pass. An interrupted run preserves completed steps. A browser that reports being hidden or frozen gives evidence of possible sleep or a tab switch. If the stream disappears without that signal, the tool uses recent ping replies for context and leaves the cause uncertain. A silent headset alone cannot establish whether it slept or lost its connection. The server stops automatically after 15 seconds without measurements during playback, or sooner if the load connection closes.

### What the numbers mean

The PC creates a 1280 × 720 animated scene at up to 60 fps and stereo test tones. The browser sends both directly via WebRTC. It captures no screen, camera, microphone or game content. **Total rate** is the combined received payload rate. It includes the adaptive **A/V rate** plus paced TCP traffic that fills the difference to the requested load. The video sender sets a ceiling of 12 Mbps or 70% of the starting target, whichever is lower. Audio is additional. The target is approximate. Transport overhead is excluded. This exercises the link while playing real media. The browser's codec, congestion control, buffering and traffic pattern differ from Steam Link. This is a flat browser video, without VR tracking or a stereoscopic render.

- **Bandwidth** passes when the average total rate reaches at least 90% of the target. The bandwidth test continues with the display off as long as the browser keeps transferring data and sending measurements.
- **Playback** checks for received media, rendered frames, at most 1% combined media packet loss, p95 jitter at most 30 ms, video gaps below 500 ms and detected audio energy. A missed threshold produces **FAIL** for that grade.
- **INCONCLUSIVE** means the receiver browser reported a hidden or paused page. The summary shows how many samples were affected, at which speeds, and whether the browser detected audio and video. A sample covers about a second. Even a brief tab switch can flag it. Setup and the two-second warmup are excluded from new measurements. A page that stays hidden into the test still counts. Visible playback faults or excessive RTP loss or jitter still count. Bandwidth remains independently graded.
- If bandwidth passed and only one speed needs confirmation, use the shortcut in **Results** to set up a one-minute test at that speed. Keep the headset on and the test page visible. For **PC preview**, keep the sender and receiver in separate visible windows.
- **INCOMPLETE** means the run stopped early or samples are missing. Both grades are incomplete for the affected step. Rerun the command and reload both pages to retry.

New CSVs store the receiver visibility flag per sample and both grades per step. For older CSVs, the report command uses the matching original HTML report's hidden-page warning, when present, to treat intervals with incoming media but no frames as unverified. Older logs lack precise visibility timestamps.

Loss uses positive changes in the receiver's audio and video RTP loss counters. TCP retries and ICMP timeouts are separate. Jitter is the larger of the audio and video RTP jitter readings sampled each second. The final value is the 95th percentile of those readings. Video gaps use browser frame callbacks. Audio energy confirms the browser decoded a signal. Only the listener can confirm the headset speakers were audible and correctly synchronized.

The PC saves one-second readings and the result in `data/stress-*.csv`. LAN runs also save simultaneous gateway and headset probes to `data/watch-*.csv`. Report includes the test result and anomalies at PC receipt times alongside Windows events. The stress result is independent of the SteamVR reset verdicts. If no game ran, zero SteamVR dropouts is expected.

### Pairing and privacy

The temporary HTTP listener uses port 8787 by default. Change it with `-Port` if busy. The sender page is loopback-only. With `-Pair`, the receiver URL contains a random session key. The first eligible browser to pair through that URL or submit the correct three-digit code within five minutes becomes the receiver. Three wrong guesses in total disable numeric pairing for that run. The QR code still works. Use only on a trusted LAN. Anyone on the same subnet can try to guess the code. Its address comes from the incoming connection, and subsequent requests must come from that address. The tool does not scan your network. Keep the QR, code and full URL private. With `-Headset`, only the specified headset IP can open the receiver. Both modes require the same IPv4 subnet on the PC's default network adapter. QR codes are generated locally using the bundled [qrcode-generator 2.0.4](https://www.npmjs.com/package/qrcode-generator/v/2.0.4) ([MIT license](stress/vendor/LICENSE)). Preview uses `/receive` for the second window. Each page loads a new session code automatically, so reload both pages after restarting the command. Pairing, measurements and extra traffic use plain local HTTP. Media uses direct WebRTC over UDP without external discovery or relay servers. Preview hosts both pages on loopback and uses the PC's own interface for media.

If the page fails to open, check the headset IP, typed URL, browser local-network permissions, LAN client isolation and whether existing firewall rules allow the connection. If the video stalls, keep both windows visible and the headset awake. The tool never changes firewall rules. Unsupported browser features, blocked UDP or a VPN can prevent pairing.

## Wired VR · Pimax, Index and other PC headsets

Choose **Wired VR** in the launcher, or run this command and open the printed PC dashboard. Omit `-Minutes` to record until you select **Finish** or press Ctrl+C.

```powershell
./vr-link-check.ps1 wired -Minutes 10
```

Use **Mark freeze** to flag an incident. Click the timeline or chart to inspect the previous five seconds. The dashboard listens only on loopback and sends no network probes. It records during normal use without generating a synthetic game load. The saved `data/wired-*.html` dashboard works offline. The matching JSONL contains samples and event labels.

- Windows snapshots present USB devices and active external DisplayPort paths once a second. Changes are PC-wide. Direct-mode displays can be hidden, and a quick disconnect and reconnect can fall between samples.
- On Windows x64 the monitor can attach to an already running SteamVR server using its installed Valve-signed OpenVR library. It retries when SteamVR is offline. [Valve’s timing definitions](https://github.com/ValveSoftware/openvr/wiki/Compositor_FrameTiming) describe the CPU estimate, total GPU time and compositor work. Values are means per sample. Reprojection counts frames with CPU, GPU or motion smoothing flags or repeated presentation. Dropped counts come from the compositor. Missing records are reported separately. SteamVR can be connected with no new frames.
- Direct Pimax OpenXR sessions that bypass SteamVR can still provide Windows and log events. The monitor checks new lines in Steam’s vrserver and vrcompositor logs and recent text logs under `%APPDATA%\pimaxclient\logs` and common `%LOCALAPPDATA%\Pimax` folders. Use `-PimaxLogDir 'D:\PimaxLogs'` or `-LogDir 'D:\Steam\logs'` to point to specific local folders. Matching is best effort for English log messages. Reports use observation times and fixed labels, without raw log lines or device IDs.

## Live VR Monitor · during a race

Start recording before launching a game. Use the headset's current Wi-Fi IPv4 address. Leave out `-Headset` for gateway-only probes. SteamVR can start before or after the monitor.

```powershell
./vr-link-check.ps1 monitor -Headset 192.168.1.42
```

1. Open the PC dashboard at [http://127.0.0.1:8787](http://127.0.0.1:8787). The PowerShell window records even if the dashboard is closed. A second monitor is optional. Check the headset ping while the headset is awake.
2. Connect via Steam Link and drive normally. The monitor leaves the game, head tracking, encoder and stream under SteamVR's control. Do not run the stress test concurrently for a clean baseline.
3. Steam Link resets and high or missed pings are logged automatically. **Mark freeze** adds a timestamp on the PC. Use it when convenient. Select a timeline entry for the readings leading up to that time, or click the plot and scrub back. **Latest sample** resumes following the live session.
4. Choose **Finish** or press Ctrl+C in PowerShell. The session report at `data/monitor-*.html` is interactive and works offline. Keep the local report and raw files private. For Windows events and a redacted timeline, run `./vr-link-check.ps1 report --share` promptly.

By default the monitor records until stopped. Set `-Minutes 30` or `-Seconds 60` to stop automatically, `-Port` for another loopback port, `-HighMs` for ping warnings, `-DataDir` for output, or `-LogDir` for a local Steam logs folder. Starting another recording requires reloading the dashboard. Each live page starts with up to the latest 120 samples. The saved report includes the full recording.

### Interpreting the monitor

- Once a second the PC records usage by logical processor, default adapter send and receive rates for all applications, and concurrent gateway and headset probes. CPU counters use the Windows Processor performance category. Hardware counters can be missing or unavailable. A dash means no measurement. The five-second view shows peaks and timeout counts.
- With the NVIDIA driver tool `nvidia-smi.exe` installed in System32, the monitor starts one hidden sampling process for GPU 0. It records GPU and video encoder utilization, temperature and used/total VRAM. Missing or stale values appear as dashes. No drivers, modules or services are installed.
- SteamVR's `vrserver.txt` supplies reset markers, connection changes, periodic counts of frames labelled NotDisplayed and performance flags. The monitor excludes session totals to avoid double counting. The time of a periodic report is when SteamVR wrote the summary. It cannot identify the precise instant of each dropped frame.
- When available, Steam Link's `vrlink_aftm_*.csv` files provide mean release spacing, encode and decode duration in milliseconds. The reader groups records by the PC's WGP Release (realtime) microsecond timestamp. These are Steam Link timing measurements. A game can render at a different cadence. Missing or zero timestamps are skipped. The dashboard shows the measurement time and leaves gaps if no recent records are available. SteamVR may buffer these files or change the format.
- A matching `watch-*.csv` keeps the existing report workflow. The `monitor-*.jsonl` file contains samples and recognized events with Unix millisecond timestamps. Only the monitor reads hardware counters. It generates no artificial bandwidth load and captures no game content. The loopback dashboard accepts local connections only.

## Ping-only watch during a session

Open PowerShell 7 in this directory. In the headset settings, open Wi-Fi and the connected network's details. Substitute the headset's current IPv4 address here.

```powershell
./vr-link-check.ps1 watch -Headset 192.168.1.42
```

If you only know the gateway, omit `-Headset`. The tool finds the default IPv4 gateway itself. It never uses a headset address from a log. In particular, `SVLDataLinkTransferUDP::Init` can show **the PC's own address**. Addresses on this PC, the gateway itself and targets outside its LAN subnet are rejected. If there are multiple gateways the tool uses Windows route metrics when available. Check the printed address, especially with a VPN. Restart watch after changing networks.

Both pings start together once a second with a 400 ms timeout. Failures and round trips of at least 50 ms print a line. Use `-HighMs 30` to change the warning level. **Ctrl+C** stops watch. Use `-Seconds 60` for a short check. Confirm that the awake headset normally replies before trusting its failure signal.

The tool flushes every sample to a new `data/watch-*.csv` alongside the script. Each row includes an ISO timestamp with offset, both targets and round trips, and the warning threshold. A blank means the headset was omitted, −1 means no successful reply, and −2 means a local probe error. Normal samples stay in the CSV and contribute to verdicts without filling the printed timeline.

## After a session

Run report promptly. SteamVR can replace its previous log even after short sessions.

```powershell
./vr-link-check.ps1 report
./vr-link-check.ps1 report -From '2026-12-09 22:00' -To '2026-12-10 00:30'
./vr-link-check.ps1 report --share > forum.txt
```

The default window is the last 12 hours. Times are local, start inclusive and end exclusive. Use `-DataDir D:\VRchecks` consistently to choose another local directory for measurements. Use `-LogDir` to point at a local Steam logs directory. Report reads the current PC's Windows history and adapter even when using another folder.

**Only post the shared copy.** Normal reports and raw measurements can contain identifiers, paths, addresses and device details. Both `--share` and `-Share` omit free text, paths, host and device names, IP and MAC addresses. Unrecognized messages become numbered shapes with counts and broad categories. Only known setting names and simple on/off values pass through. Dates and times remain visible. Redirecting the output as shown saves a separate copy. The original logs stay untouched.

## Reading the timeline

One timeout and its complementary `HandleUnrecoverableError` marker within 100 ms count once. Either alone counts. A gap over three seconds or a new UDP initialization starts a new dropout. A single reset can be a flash. Duration is the first-to-last reset span, so a single reset shows zero seconds. Connection inactivity appears separately. SteamVR's nearby ProblemAttribution flags cover a ±15 second margin within a session. They can describe other frames. For example, AppSlow and EncodeSlow suggest investigating the app or encoder. NetworkSlow, PingSpike and receive loss can flag a transport problem.

Each verdict is a correlation. The rules below are in priority order.

| Verdict | Evidence and interpretation |
| --- | --- |
| Not enough evidence near a reboot | Within 60 seconds of a recorded boot or shutdown, suppress link attribution even with failed pings. Exclude these disconnects and those without System history from daily totals. This conservative margin can hide genuine faults near restarts. |
| PC wired link dropped | A NetworkProfile disconnect overlaps the reset group within two seconds. Match a reconnect by profile ID, or use just the disconnect time if unmatched. This is independent evidence even without watch. A known non-Ethernet default adapter makes the verdict inconclusive. Check the PC adapter, driver, cable and port. |
| Router stopped answering | A gateway ping failed within one second of the group, with NetworkProfile coverage and no matching disconnect. The wired path or ICMP filtering can give the same result. |
| Wi-Fi to the headset | The gateway stayed responsive and the headset failed a concurrent ping. A sleeping headset or blocked ICMP can look similar. |
| Network looked fine | Both targets replied below threshold throughout the sampled span, with no gap over 1.5 seconds. Check SteamVR hints and the PC or application. |
| Not enough evidence | No conclusive observations, missing measurements, ambiguous targets, or high latency alone. No verdict is invented from SteamVR flags alone. |

The daily counts use **all retained NetworkProfile history** and include all profiles. A profile transition does not identify the physical port. The adapter snapshot reflects today's default route and settings. A missing or rotated log cannot prove there were zero dropouts. Local SteamVR timestamps can be ambiguous across daylight saving changes.

## Inputs and limits

- Steam comes from `HKCU\Software\Valve\Steam\SteamPath`, with machine-wide Steam InstallPath as fallback. The reader opens current and `.previous.txt` versions of vrserver, vrcompositor and vrmonitor in Steam's logs directory. It reads English timestamps such as `Wed Dec 09 2026 22:14:57.196`. The reader boundary is `Read-SteamLink` in [lib/SteamLink.ps1](lib/SteamLink.ps1). This reset analysis applies only to Steam Link.
- Unknown lines mentioning VRLink, resets, timeouts, packet loss or disconnects are grouped by shape at the end. Review the local version when SteamVR changes wording. An undated line is included across retained files because its window cannot be established. Ordinary startup and teardown messages can also appear.
- Windows supplies NetworkProfile/Operational 10001 and 10000, System Kernel-Power 109 and Kernel-General 12 and 13. Reads use the provider and ID. Missing event history limits attribution.
- Local .NET interfaces, Get-NetRoute when needed, Get-NetAdapter and Get-NetAdapterAdvancedProperty identify the default link and power settings. If adapter cmdlets are blocked, the reader matches the interface ID in the local network class registry and reads driver settings there.
- No admin rights, system or adapter changes, telemetry, update checks, uploads, downloads, or remote services. The monitor and watch modes send local probes. Stress and optional load modes generate local test traffic. The scripts write measurement files locally. Report prints to standard output.
- This cannot see Wi-Fi interference or roaming directly, inspect anything inside the headset, measure frame timing, or distinguish a GPU stall from a busy CPU. One-second ICMP samples can miss short losses and do not measure video throughput.

## Optional load test

Only available with an existing `iperf3.exe` on PATH and an iperf3 server you control on the same LAN. Substitute its IPv4 address. This actively consumes bandwidth and can disrupt play.

```powershell
./vr-link-check.ps1 load -Target 192.168.1.50 -Minutes 2
```

A completed TCP client run saves full zero-byte intervals (at least 0.9 seconds) in `data/load-*.csv`. Report shows these at the iperf3 start time plus interval offsets, with approximately one-second precision. They add context without deciding a verdict. No iperf3 binary is downloaded or bundled.

## Tests and license

```powershell
./tests/run.ps1
```

Tests use synthetic SteamVR and event fixtures, local-time CSV samples, A/V sweeps, interruption cases and iperf3 intervals. They need no headset, Steam install, event access or live traffic. Never commit session logs or reports. The default data directory is ignored by Git.

[MIT](LICENSE)
