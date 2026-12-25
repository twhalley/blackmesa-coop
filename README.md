# Black Mesa co-op server

A private Black Mesa co-op server ([SourceCoop](https://github.com/ampreeT/SourceCoop))
for you and your friends. One script installs everything and starts it, on
Windows or on Linux.

Only people who have the address and the password can join. The server is not
in Steam's server list, does not answer server-browser queries, has remote
console switched off and needs one UDP port.

- [Host it on Windows](#host-it-on-windows)
- [Host it on Linux](#host-it-on-linux)
- [How everyone joins](#how-everyone-joins)
- [While playing](#while-playing)
- [After a game update](#after-a-game-update)

## Host it on Windows

You need:

- Windows 10 or 11.
- Black Mesa installed through Steam, up to date, with no beta branch selected.
  The server copies its maps from it so they match what players have.
- About 40 GB free on the drive the game is on.
- For friends outside your house: access to your router's settings page.

### Start it

1. On this page press the green **Code** button, then **Download ZIP**.
   Right-click the ZIP and choose **Extract All**. Keep the extracted folder:
   your settings live in it.
2. If you are going to play on this PC as well, first give the game its
   `-console` launch option (see [How everyone joins](#how-everyone-joins)),
   then open Black Mesa and leave it at its main menu. Steam may refuse to
   start the game while the server is running.
3. Double-click **Start-Windows-Server.cmd**. If Windows asks whether to run
   it, allow it (on the blue "Windows protected your PC" box: **More info**,
   then **Run anyway**).
4. It asks once for permission to add a firewall rule: choose **Yes**. The
   first run then downloads the dedicated server from Steam, about 35 GB, so
   leave it to get on with it.
5. A second window opens: that is the server. The first window then shows the
   password and the two `connect` lines, one for you and one for your friends.
   Leave both windows open while you play: the first one remembers the map
   you reached and tidies up the router when the server stops.

To stop the server, type `quit` in the server window. Stop it when you are not
playing. Double-click the file again next time: it carries on from the last
map reached.

### Let your friends reach it

Friends over the internet can only get in if your router sends UDP port 27016
to the PC running the server. (The Windows script uses 27016 and not the usual
27015, because the game can take 27015 for itself when it is open on the same
PC.)

The script asks the router to do that by itself (UPnP) and tells you whether
it worked. If it says the port could not be opened:

1. Open your router's settings page and find "Port forwarding".
2. Forward **UDP 27016** to the address the script shows for this PC (it
   starts `192.168.` on most home networks). UDP only, not TCP.
3. In the router's DHCP settings, reserve that address for this PC so it does
   not change.

You cannot test this from inside your own house: the internet address gets no
answer there. Ask a friend to try. Home connections change address now and
then, so if it worked last week and not today, check the address again.

### Other commands

Open the extracted folder, click the address bar, type `cmd` and press Enter.
Then type one of these lines and press Enter:

- `Start-Windows-Server.cmd info` shows the password and connect lines again.
- `Start-Windows-Server.cmd start -Fresh` starts the campaign from the
  beginning.
- `Start-Windows-Server.cmd start -Map bm_c1a0a` starts on the map you name.
- `Start-Windows-Server.cmd update` is for after a game update (see below).

Settings, including the password, are in `windows\config.env`. Open it with
Notepad, change it, save, and start the server again.

### If something goes wrong

- **"UDP port 27016 is in use"**: another program has the port. Close it, or
  change `PORT` in `windows\config.env` and forward that port instead.
- **Windows asks whether to let the server (srcds) through the firewall**:
  choose **Allow** (on Windows 10 tick both boxes first). Never Cancel:
  Windows then blocks the server. It only asks if the script's own firewall
  rule was not added. If you did press Cancel, start the server again and
  answer **Yes** when it asks for permission: that removes the block. Should
  friends still be kept out, press Start, type `wf.msc`, press Enter, open
  **Inbound Rules** and delete every rule with a red blocked icon whose
  Program column ends in `srcds.exe`.
- **Smart App Control blocked the file** (some Windows 11 PCs): there is no
  Run anyway button for that one. Delete the extracted folder, right-click the
  ZIP, choose **Properties**, tick **Unblock**, press **OK** and extract it
  again. If it is blocked again, or the window fills with red text about a
  "language mode", the script cannot run while Smart App Control is on. This
  has not been tried on such a PC.
- **The server window has frozen**: you clicked inside it, which pauses it.
  Press Esc in that window.
- **Steam will not start the game**: it thinks the game is already running,
  because of the server. Stop the server, open the game, start the server.
- **Friends cannot connect**: check the port forward above (UDP, the right
  PC), switch off any VPN on the hosting PC, and check your public address has
  not changed. Some internet providers, mostly mobile and some fibre ones,
  share one public address between many customers. Port forwarding cannot work
  on those.
- **"Your map differs from the server's"**: someone's game and the server are
  on different versions. See [After a game update](#after-a-game-update).
- The line `Unable to load plugin "addons/metamod/bin/win64/server"` in the
  server window is normal. To see that the co-op add-on is running, type
  `sm plugins list` in the server window: SourceCoop should be in the list.
- Anything else: the script stops with a message that says what failed. The
  server's own messages are in `server\bms\console.log` inside the
  `BlackMesaCoop` folder.

### What it changes on your PC

- A folder for the server files, `BlackMesaCoop` at the top of the drive your
  game is on (`DATA_DIR` in the settings).
- `windows\config.env` in the extracted folder.
- One inbound rule in Windows Defender Firewall, "Black Mesa co-op server",
  which lets the server program (`srcds.exe`) and nothing else receive
  connections. Only the one UDP port is opened on the router.
- While the server runs, a port mapping on the router if it supports UPnP. It
  is removed when the server stops, provided the first window is still open at
  that moment. If that window was closed first, or the PC was shut down with
  the server running, the mapping stays on the router until the next time the
  server is started and stopped normally.

The game's own folder is only read. To remove everything, delete the two
folders and the firewall rule.

Blue Shift is not in the Windows script yet.

## Host it on Linux

The server runs in a rootless podman container. You need podman 5.3 or newer
(`podman --version`), about 36 GB free, and Black Mesa installed through Steam
on the same PC. It has been run on Arch Linux only.

    ./bmcoop init /path/with/space    # once: creates config.env with a password
    ./bmcoop start                    # Black Mesa campaign, carries on from the last map reached
    ./bmcoop start bshift             # Blue Shift instead
    ./bmcoop info                     # the lines to send your friends
    ./bmcoop status                   # which map, who is on
    ./bmcoop stop                     # when you have finished

`start` installs anything that is missing first. One campaign runs at a time.
`./bmcoop` on its own lists every command.

Start the server before you open the game. Opened first, the game takes UDP
27015 for itself and `start` then fails because the port is in use: close the
game, start the server, open the game again.

Once, so that friends can reach it:

1. On the router, forward **UDP 27015** to this PC. `./bmcoop doctor` prints
   this PC's address. UDP only, not TCP.
2. In the router's DHCP settings, reserve that address for this PC.
3. If this PC runs a firewall (ufw, firewalld, or an nftables or iptables rule
   set), allow incoming UDP 27015 in it. With ufw: `sudo ufw allow 27015/udp`.
   A firewall on the PC keeps friends out while everything looks fine from
   the PC itself; `./bmcoop doctor` checks ufw and `/etc/nftables.conf`.

The password is in `config.env` (`SERVER_PASSWORD`). Change it there and
restart.

### What the server can reach

The running server can reach the internet, which it needs for Steam, but not
your router, the other devices on your network, or the PC itself. If `start`
ever fails with a message about network rules, set `LAN_ISOLATION=off` in
`config.env`.

## How everyone joins

Everyone needs Black Mesa on Steam, up to date, with no beta branch selected.
Nothing else to install.

1. Steam, right-click Black Mesa, Properties, Launch Options: `-console`
2. Start the game and type in the console:

       password THE-PASSWORD
       connect ADDRESS:PORT

The host's script shows both lines with the real values filled in, twice:

- **The host, and anyone else in the host's house**, use the home-network
  address (it starts `192.168.` on most networks). Not `localhost`, and not
  the internet address: neither gets an answer on the hosting PC.
- **Everyone else** uses the internet address.

## While playing

- Chat commands for everyone: `!coopmenu`, `!changemap` (a vote), `!skipintro`,
  `!restartmap`, `!thirdperson`. Stuck in the scenery: type `stuck` in the
  game console.
- Change map from the server. Windows: type `changelevel bm_c1a0a` in the
  server window. Linux: `./bmcoop cmd "changelevel bm_c1a0a"`.
- Weapons carry over from map to map, but not across a server restart unless
  you save them. Windows: type `sc_save coop` in the server window before
  `quit`, and `sc_load coop` next time once everyone is back in. Linux:
  `./bmcoop stop` saves them, `./bmcoop load` hands them back.
- To make yourself an in-game admin, put your Steam ID in `ADMINS` in the
  settings file. `status` in the server window (Linux: `./bmcoop status`)
  shows it while you are connected.
- On Linux the server restarts by itself on the same map if it crashes. On
  Windows, start it again: it resumes on the last map reached.

### Blue Shift (Linux hosts only for now)

Everyone needs the mod. Subscribe to
[Black Mesa: Blue Shift](https://steamcommunity.com/sharedfiles/filedetails/?id=2424633574)
on the Steam Workshop, start Black Mesa, then Add-ons, Games, Black Mesa: Blue
Shift. The game restarts into the mod; join from its console as above.

On Linux the mod's authors only support running Black Mesa through Proton
(Properties, Compatibility, force a Steam Play compatibility tool). It may not
start from the Linux version of the game.

Blue Shift co-op is a community add-on on top of a mod, so expect rough edges.
Its authors say the map `bs_c2m0d` is a dead end; move on with
`./bmcoop cmd "changelevel bs_c3m0a"`. The same command gets you past any other
map that will not let you progress.

## After a game update

Steam updates everyone's game by itself. The server stays as it was, and then
nobody can join.

1. Look at the [SourceCoop releases](https://github.com/ampreeT/SourceCoop/releases)
   for one made for the new game version. Until there is one, co-op does not
   work on the new version, and there is nothing to do but wait.
2. Put its download address and SHA-256 in `versions.env`. If you got this
   project from someone else, download it again once they have done that, and
   on Windows copy your `windows\config.env` into the new folder.
3. Windows: `Start-Windows-Server.cmd update`. Linux: `./bmcoop update`.

A beta of the next game update has been out since 19 December 2026 and can
become the normal version at any time, so expect to do this once soon. Do not
run `update` before SourceCoop has a matching release: it would move the
server to a version co-op does not work on yet.

## Known problems

From SourceCoop's issue list, not from this set-up:

- Gonarch can freeze on `bm_c4a2b`.
- `bm_c4a2c` can skip ahead to `bm_c4a3c`.
- "Dynamic Light Quality: POTATO" crashes the game when flashlights are on.
  Use Low or higher.

Four Xen maps are broken in SourceCoop's current release (1.7-beta1): its map
configs point at checkpoints that Black Mesa's November 2026 maps no longer
have. The fix waiting to be merged there, pull request #382, is applied by
both installers. See `windows/xen-fix/NOTICE.md`.

## What has been tested

- **Linux** (Arch Linux, podman 6.2): played from the game on the hosting PC,
  over the home-network address. Joining with the password works, a wrong
  password is refused, maps advance and a restart resumes on the right map.
  The server gives no answer to server-browser queries. From outside the
  house it answers the join handshake through the router's port forward;
  nobody has joined from outside yet.
- **Windows**: not yet run on a real Windows PC. Two things were checked on
  Linux instead. The script's install steps were run against the real Windows
  server files: downloads, checksums, unpacking, map sync and config files.
  And the Windows server program was started under Wine with these add-ons:
  SourceCoop loads without errors, a Xen map loads, and the server answers the
  join handshake when started with `-nomaster`, the option that keeps it out
  of the server list. Its login to Steam could not be checked that way, so
  staying unlisted has not been seen on Windows itself. Finding Steam in the
  registry, the firewall rule and the router step have only been read
  through, not run. If Steam or the game cannot be found, the script stops
  and says so. If the firewall or router step fails, it says so and carries
  on.
- Blue Shift has not been joined from a game yet, and saving and restoring
  weapons across a restart has not been tried with players.

## What is where

- `Start-Windows-Server.cmd`, `windows/`: the Windows script and its files.
- `bmcoop`, `Containerfile`, `container/`, `config.env.example`: the Linux
  script and what runs inside its container. The Windows script also reads
  the checksum files in `container/pins/`.
- `versions.env`: the exact versions of Metamod:Source, SourceMod and
  SourceCoop that get downloaded. Each download is checked against its SHA-256
  before anything from it is used.
- Your settings (`windows\config.env` or `config.env`) hold the password. Keep
  them to yourself; they are not part of this repository.

SteamCMD and the dedicated server come straight from Valve, Metamod:Source and
SourceMod from AlliedModders, SourceCoop from its GitHub releases. On Linux
the container is built from the official Debian 12 image (pinned by digest)
and a few Debian packages, and Blue Shift adds files from
BlueShiftCoop-Continued on GitHub at one pinned commit, checked against
SHA-256 sums.

## Credits and licences

This project only installs and configures other people's work:

- [SourceCoop](https://github.com/ampreeT/SourceCoop) by ampreeT, Alienmario
  and contributors: the co-op itself.
- [Metamod:Source](https://www.metamodsource.net/) and
  [SourceMod](https://www.sourcemod.net/) by AlliedModders.
- [BlueShiftCoop-Continued](https://github.com/stitchfaced/BlueShiftCoop-Continued)
  by stitchfaced, continuing BerntA's BlueShiftCoop.
- Black Mesa by Crowbar Collective, and Black Mesa: Blue Shift by the HECU
  Collective.

It is not affiliated with any of them.

A few files here are derived from SourceCoop and BlueShiftCoop-Continued and
stay under their licence, the GNU General Public License v3.0
(`LICENSES/GPL-3.0.txt`): the four map configs in `windows/xen-fix/` and the
two patches in `container/patches/`.
