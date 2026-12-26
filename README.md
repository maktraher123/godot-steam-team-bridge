# Godot Steam Team Bridge

Real-time collaborative editing in **Godot 4.8** over **Steam P2P** — no Radmin VPN, ZeroTier, or port forwarding required.

Combines:
- **Godot Team Create** (`addons/team_create`) — live scene sync, collaborative script editing, chat, file sync.
- **GodotSteam 4.15 GDExtension** (`addons/godotsteam`) — Steamworks P2P & lobby API compatible with Steam's Godot 4.8 build.
- **Steam Team Bridge** (`addons/steam_team_bridge`) — tunnels Team Create's ENet UDP + HTTP TCP traffic directly through Steam P2P (`AppID 480`).

## Quick Start

Both you and your friend need **Steam running** and **Godot 4.8 (Steam)**.

### Host
1. Open this project in Godot 4.8.
2. Open bottom panel **Steam Bridge** → click **Создать Steam-лобби (Хост)**.
3. Copy the **Lobby ID** (or click **Пригласить друга**).
4. Open **Team Create** → start **Host** on port `25567`.

### Friend (Client)
1. Clone this repository and open `project.godot` in Godot 4.8.
2. Open **Steam Bridge** → paste **Lobby ID** → click **Подключиться (Клиент)**.
3. Open **Team Create** → **Join** `127.0.0.1`, port `25568`.

## Architecture

- **Channel 0 (UDP / ENet):** Unreliable no-delay Steam P2P packets forwarded between client's local port `25568` and host's `127.0.0.1:25567` (one local `PacketPeerUDP` per remote Steam ID).
- **Channel 1 (TCP / HTTP file sync):** Reliable Steam P2P framed messages (`OPEN`, `DATA`, `CLOSE`) multiplexed by `conn_id` with a host-side pending buffer while connecting to `127.0.0.1:25567`.

## License

MIT (see `LICENSE`). Third-party addons (`addons/team_create`, `addons/godotsteam`) retain their respective licenses.
