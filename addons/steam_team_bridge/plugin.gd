@tool
extends EditorPlugin

const APP_ID := 480
const CH_UDP := 0
const CH_TCP := 1

const P2P_SEND_UNRELIABLE := 0
const P2P_SEND_UNRELIABLE_NO_DELAY := 1
const P2P_SEND_RELIABLE := 2

const LOBBY_TYPE_FRIENDS_ONLY := 1
const MAX_LOBBY_MEMBERS := 10

const MSG_TCP_OPEN := 1
const MSG_TCP_DATA := 2
const MSG_TCP_CLOSE := 3
const TCP_CHUNK_SIZE := 32768

const HOST_TARGET_PORT := 25567
const CLIENT_LOCAL_PORT := 25568

enum Mode { IDLE, HOST, CLIENT }

var _steam = null
var _steam_ok := false
var _mode := Mode.IDLE
var _lobby_id := 0
var _host_steam_id := 0

# Host state
var _host_udp_map: Dictionary = {} # steam_id -> PacketPeerUDP connected to 127.0.0.1:HOST_TARGET_PORT
var _host_tcp_map: Dictionary = {} # "steam_id:conn_id" -> {steam_id, conn_id, peer: StreamPeerTCP, was_connected: bool}

# Client state
var _client_udp: PacketPeerUDP = null
var _client_udp_last_host := ""
var _client_udp_last_port := 0
var _client_tcp_server: TCPServer = null
var _client_tcp_map: Dictionary = {} # conn_id -> StreamPeerTCP
var _next_conn_id := 1

# UI
var _panel: VBoxContainer
var _status_lbl: Label
var _lobby_edit: LineEdit
var _join_edit: LineEdit
var _log_lbl: RichTextLabel
var _host_btn: Button
var _invite_btn: Button
var _join_btn: Button
var _stop_btn: Button
var _copy_addr_btn: Button

var _signals_connected := false


func _enter_tree() -> void:
	_build_ui()
	add_control_to_bottom_panel(_panel, "Steam Bridge")
	_init_steam()


func _exit_tree() -> void:
	_stop_bridge()
	if _panel:
		remove_control_from_bottom_panel(_panel)
		_panel.queue_free()
		_panel = null


func _build_ui() -> void:
	_panel = VBoxContainer.new()
	_panel.custom_minimum_size = Vector2(0, 150)

	_status_lbl = Label.new()
	_status_lbl.text = "Steam: инициализация..."
	_panel.add_child(_status_lbl)

	var host_row := HBoxContainer.new()
	_host_btn = Button.new()
	_host_btn.text = "Создать Steam-лобби (Хост)"
	_host_btn.pressed.connect(_on_host_pressed)
	host_row.add_child(_host_btn)

	_lobby_edit = LineEdit.new()
	_lobby_edit.placeholder_text = "Lobby ID (появится после создания)"
	_lobby_edit.editable = false
	_lobby_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	host_row.add_child(_lobby_edit)

	var copy_lobby_btn := Button.new()
	copy_lobby_btn.text = "Копировать ID"
	copy_lobby_btn.pressed.connect(func():
		if _lobby_id > 0:
			DisplayServer.clipboard_set(str(_lobby_id))
			_log("Lobby ID скопирован в буфер.")
	)
	host_row.add_child(copy_lobby_btn)

	_invite_btn = Button.new()
	_invite_btn.text = "Пригласить друга"
	_invite_btn.disabled = true
	_invite_btn.pressed.connect(func():
		if _steam_ok and _lobby_id > 0 and _steam.has_method("activateGameOverlayInviteDialog"):
			_steam.activateGameOverlayInviteDialog(_lobby_id)
	)
	host_row.add_child(_invite_btn)
	_panel.add_child(host_row)

	var join_row := HBoxContainer.new()
	_join_edit = LineEdit.new()
	_join_edit.placeholder_text = "Вставьте Lobby ID друга"
	_join_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	join_row.add_child(_join_edit)

	_join_btn = Button.new()
	_join_btn.text = "Подключиться (Клиент)"
	_join_btn.pressed.connect(_on_join_pressed)
	join_row.add_child(_join_btn)

	_copy_addr_btn = Button.new()
	_copy_addr_btn.text = "Копировать 127.0.0.1:%d" % CLIENT_LOCAL_PORT
	_copy_addr_btn.pressed.connect(func():
		DisplayServer.clipboard_set("127.0.0.1:%d" % CLIENT_LOCAL_PORT)
		_log("Адрес 127.0.0.1:%d скопирован для Team Create." % CLIENT_LOCAL_PORT)
	)
	join_row.add_child(_copy_addr_btn)

	_stop_btn = Button.new()
	_stop_btn.text = "Отключить"
	_stop_btn.disabled = true
	_stop_btn.pressed.connect(_stop_bridge)
	join_row.add_child(_stop_btn)
	_panel.add_child(join_row)

	var hint := Label.new()
	hint.text = "Хост: Team Create → Host (порт %d). Друг: Team Create → Join → IP 127.0.0.1, порт %d." % [HOST_TARGET_PORT, CLIENT_LOCAL_PORT]
	_panel.add_child(hint)

	_log_lbl = RichTextLabel.new()
	_log_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_log_lbl.scroll_following = true
	_panel.add_child(_log_lbl)


func _log(msg: String) -> void:
	if _log_lbl:
		_log_lbl.append_text("[SteamBridge] %s\n" % msg)
	print("[SteamBridge] ", msg)


func _init_steam() -> void:
	if not Engine.has_singleton("Steam"):
		_status_lbl.text = "Steam: синглтон GodotSteam не найден (перезапустите Godot)."
		_log("Не найден Engine singleton 'Steam'. Убедитесь, что GodotSteam GDExtension загружен.")
		return

	_steam = Engine.get_singleton("Steam")
	var ok := false
	var detail := ""
	if _steam.has_method("steamInitEx"):
		var res: Dictionary = _steam.steamInitEx()
		ok = int(res.get("status", 1)) == 0
		detail = str(res.get("verbal", ""))
	elif _steam.has_method("steamInit"):
		var res = _steam.steamInit(APP_ID)
		if res is Dictionary:
			ok = int(res.get("status", 1)) == 0
			detail = str(res.get("verbal", ""))
		else:
			ok = bool(res)
	else:
		detail = "Нет метода steamInitEx/steamInit"

	if not ok:
		_steam_ok = false
		_status_lbl.text = "Steam: не подключен (%s). Запустите клиент Steam!" % detail
		_log("Ошибка steamInit: %s" % detail)
		return

	_steam_ok = true
	var my_name: String = str(_steam.getPersonaName())
	var my_id: int = int(_steam.getSteamID())
	_status_lbl.text = "Steam OK: %s (ID: %d | AppID %d)" % [my_name, my_id, APP_ID]
	_log("Подключено к Steam как %s." % my_name)

	if not _signals_connected:
		_signals_connected = true
		if _steam.has_signal("lobby_created"):
			_steam.lobby_created.connect(_on_lobby_created)
		if _steam.has_signal("lobby_joined"):
			_steam.lobby_joined.connect(_on_lobby_joined)
		if _steam.has_signal("p2p_session_request"):
			_steam.p2p_session_request.connect(_on_p2p_session_request)
		if _steam.has_signal("join_requested"):
			_steam.join_requested.connect(_on_join_requested)


func _on_host_pressed() -> void:
	if not _steam_ok:
		_init_steam()
		if not _steam_ok:
			return
	_stop_bridge()
	_mode = Mode.HOST
	_steam.createLobby(LOBBY_TYPE_FRIENDS_ONLY, MAX_LOBBY_MEMBERS)
	_log("Создание Steam-лобби (только для друзей)...")


func _on_join_pressed() -> void:
	if not _steam_ok:
		_init_steam()
		if not _steam_ok:
			return
	var raw := _join_edit.text.strip_edges()
	if not raw.is_valid_int():
		_log("Введите корректный числовой Lobby ID.")
		return
	_stop_bridge()
	_mode = Mode.CLIENT
	_steam.joinLobby(int(raw))
	_log("Подключение к Steam-лобби %s..." % raw)


func _on_join_requested(lobby_id: int, _friend_id: int) -> void:
	if not _steam_ok:
		return
	_stop_bridge()
	_mode = Mode.CLIENT
	_join_edit.text = str(lobby_id)
	_steam.joinLobby(lobby_id)
	_log("Приглашение принято! Вход в лобби %d..." % lobby_id)


func _on_lobby_created(connect_status: int, lobby_id: int) -> void:
	if connect_status != 1:
		_log("Не удалось создать лобби (код %d)." % connect_status)
		_stop_bridge()
		return
	_lobby_id = lobby_id
	_lobby_edit.text = str(lobby_id)
	DisplayServer.clipboard_set(str(lobby_id))
	_invite_btn.disabled = false
	_stop_btn.disabled = false
	_log("Лобби создано! ID %d (скопирован). Теперь запустите хост в Team Create (порт %d)." % [lobby_id, HOST_TARGET_PORT])


func _on_lobby_joined(lobby_id: int, _permissions: int, _locked: bool, response: int) -> void:
	if response != 1:
		_log("Не удалось войти в лобби %d (код %d)." % [lobby_id, response])
		_stop_bridge()
		return
	_lobby_id = lobby_id
	_host_steam_id = int(_steam.getLobbyOwner(lobby_id))
	if _host_steam_id == int(_steam.getSteamID()):
		# Host's own lobby_joined callback
		return
	_mode = Mode.CLIENT
	_stop_btn.disabled = false
	_start_client_proxies()
	_log("Вошли в лобби %d (хост %d). В Team Create подключитесь к 127.0.0.1:%d!" % [lobby_id, _host_steam_id, CLIENT_LOCAL_PORT])


func _on_p2p_session_request(remote_id: int) -> void:
	if _steam_ok and _mode != Mode.IDLE:
		_steam.acceptP2PSessionWithUser(remote_id)
		_log("Принята Steam P2P-сессия от %d." % remote_id)


func _start_client_proxies() -> void:
	_client_udp = PacketPeerUDP.new()
	var u_err := _client_udp.bind(CLIENT_LOCAL_PORT, "127.0.0.1")
	if u_err != OK:
		_log("Ошибка UDP-прокси на 127.0.0.1:%d (err=%d)" % [CLIENT_LOCAL_PORT, u_err])

	_client_tcp_server = TCPServer.new()
	var t_err := _client_tcp_server.listen(CLIENT_LOCAL_PORT, "127.0.0.1")
	if t_err != OK:
		_log("Ошибка TCP-прокси на 127.0.0.1:%d (err=%d)" % [CLIENT_LOCAL_PORT, t_err])


func _stop_bridge() -> void:
	for k in _host_udp_map.keys():
		var u: PacketPeerUDP = _host_udp_map[k]
		u.close()
	_host_udp_map.clear()

	for k in _host_tcp_map.keys():
		var entry: Dictionary = _host_tcp_map[k]
		entry.peer.disconnect_from_host()
	_host_tcp_map.clear()

	if _client_udp:
		_client_udp.close()
		_client_udp = null
	_client_udp_last_host = ""
	_client_udp_last_port = 0

	if _client_tcp_server:
		_client_tcp_server.stop()
		_client_tcp_server = null
	for k in _client_tcp_map.keys():
		var p: StreamPeerTCP = _client_tcp_map[k]
		p.disconnect_from_host()
	_client_tcp_map.clear()

	if _steam_ok and _lobby_id > 0:
		_steam.leaveLobby(_lobby_id)
	_lobby_id = 0
	_host_steam_id = 0
	_mode = Mode.IDLE
	if _invite_btn:
		_invite_btn.disabled = true
	if _stop_btn:
		_stop_btn.disabled = true
	if _lobby_edit:
		_lobby_edit.text = ""


func _process(_delta: float) -> void:
	if not _steam_ok:
		return
	_steam.run_callbacks()
	if _mode == Mode.HOST:
		_pump_host()
	elif _mode == Mode.CLIENT:
		_pump_client()


func _read_p2p(channel: int) -> Dictionary:
	var size: int = int(_steam.getAvailableP2PPacketSize(channel))
	if size <= 0:
		return {}
	return _steam.readP2PPacket(size, channel)


func _get_remote_id(pkt: Dictionary) -> int:
	if pkt.has("remote_steam_id"):
		return int(pkt["remote_steam_id"])
	if pkt.has("steam_id_remote"):
		return int(pkt["steam_id_remote"])
	return 0


func _make_tcp_msg(msg_type: int, conn_id: int, payload: PackedByteArray = PackedByteArray()) -> PackedByteArray:
	var buf := PackedByteArray()
	buf.resize(5 + payload.size())
	buf[0] = msg_type
	buf.encode_u32(1, conn_id)
	if payload.size() > 0:
		for i in payload.size():
			buf[5 + i] = payload[i]
	return buf


func _pump_host() -> void:
	# 1. Steam UDP -> local Team Create ENet server
	for _i in 64:
		var pkt := _read_p2p(CH_UDP)
		if pkt.is_empty():
			break
		var rid := _get_remote_id(pkt)
		var data: PackedByteArray = pkt.get("data", PackedByteArray())
		if rid == 0 or data.is_empty():
			continue
		if not _host_udp_map.has(rid):
			var u := PacketPeerUDP.new()
			u.connect_to_host("127.0.0.1", HOST_TARGET_PORT)
			_host_udp_map[rid] = u
		var udp: PacketPeerUDP = _host_udp_map[rid]
		udp.put_packet(data)

	# 2. Local Team Create ENet replies -> Steam UDP
	for rid in _host_udp_map.keys():
		var udp: PacketPeerUDP = _host_udp_map[rid]
		while udp.get_available_packet_count() > 0:
			var reply := udp.get_packet()
			if reply.size() > 0:
				_steam.sendP2PPacket(int(rid), reply, P2P_SEND_UNRELIABLE_NO_DELAY, CH_UDP)

	# 3. Steam TCP -> local Team Create HTTP server
	for _i in 64:
		var pkt := _read_p2p(CH_TCP)
		if pkt.is_empty():
			break
		var rid := _get_remote_id(pkt)
		var data: PackedByteArray = pkt.get("data", PackedByteArray())
		if rid == 0 or data.size() < 5:
			continue
		var mtype := data[0]
		var cid := data.decode_u32(1)
		var key := "%d:%d" % [rid, cid]
		if mtype == MSG_TCP_OPEN:
			var tcp := StreamPeerTCP.new()
			tcp.connect_to_host("127.0.0.1", HOST_TARGET_PORT)
			_host_tcp_map[key] = {"steam_id": rid, "conn_id": cid, "peer": tcp, "pending": PackedByteArray()}
		elif mtype == MSG_TCP_DATA:
			if _host_tcp_map.has(key):
				var entry: Dictionary = _host_tcp_map[key]
				var p: StreamPeerTCP = entry["peer"]
				p.poll()
				if p.get_status() == StreamPeerTCP.STATUS_CONNECTED and entry["pending"].is_empty():
					p.put_data(data.slice(5))
				else:
					entry["pending"].append_array(data.slice(5))
		elif mtype == MSG_TCP_CLOSE:
			if _host_tcp_map.has(key):
				var entry: Dictionary = _host_tcp_map[key]
				entry["peer"].disconnect_from_host()
				_host_tcp_map.erase(key)

	# 4. Local Team Create HTTP replies -> Steam TCP
	for key in _host_tcp_map.keys():
		var entry: Dictionary = _host_tcp_map[key]
		var p: StreamPeerTCP = entry["peer"]
		p.poll()
		var st := p.get_status()
		if st == StreamPeerTCP.STATUS_CONNECTED:
			if not entry["pending"].is_empty():
				var pend: PackedByteArray = entry["pending"]
				entry["pending"] = PackedByteArray()
				p.put_data(pend)
			var avail := p.get_available_bytes()
			if avail > 0:
				var chunk := mini(avail, TCP_CHUNK_SIZE)
				var res := p.get_data(chunk)
				if res[0] == OK and res[1].size() > 0:
					var out := _make_tcp_msg(MSG_TCP_DATA, int(entry["conn_id"]), res[1])
					_steam.sendP2PPacket(int(entry["steam_id"]), out, P2P_SEND_RELIABLE, CH_TCP)
		elif st == StreamPeerTCP.STATUS_NONE or st == StreamPeerTCP.STATUS_ERROR:
			var out := _make_tcp_msg(MSG_TCP_CLOSE, int(entry["conn_id"]))
			_steam.sendP2PPacket(int(entry["steam_id"]), out, P2P_SEND_RELIABLE, CH_TCP)
			_host_tcp_map.erase(key)


func _pump_client() -> void:
	if _host_steam_id == 0:
		return

	# 1. Local Team Create ENet client UDP -> Steam UDP
	if _client_udp:
		while _client_udp.get_available_packet_count() > 0:
			var data := _client_udp.get_packet()
			_client_udp_last_host = _client_udp.get_packet_ip()
			_client_udp_last_port = _client_udp.get_packet_port()
			if data.size() > 0:
				_steam.sendP2PPacket(_host_steam_id, data, P2P_SEND_UNRELIABLE_NO_DELAY, CH_UDP)

	# 2. Steam UDP -> local Team Create ENet client
	for _i in 64:
		var pkt := _read_p2p(CH_UDP)
		if pkt.is_empty():
			break
		var data: PackedByteArray = pkt.get("data", PackedByteArray())
		if data.size() > 0 and _client_udp and _client_udp_last_port > 0:
			_client_udp.set_dest_address(_client_udp_last_host, _client_udp_last_port)
			_client_udp.put_packet(data)

	# 3. Accept local HTTP connections from Team Create client
	if _client_tcp_server and _client_tcp_server.is_listening():
		while _client_tcp_server.is_connection_available():
			var tcp := _client_tcp_server.take_connection()
			if tcp:
				var cid := _next_conn_id
				_next_conn_id += 1
				_client_tcp_map[cid] = tcp
				_steam.sendP2PPacket(_host_steam_id, _make_tcp_msg(MSG_TCP_OPEN, cid), P2P_SEND_RELIABLE, CH_TCP)

	# 4. Local HTTP bytes -> Steam TCP
	for cid in _client_tcp_map.keys():
		var p: StreamPeerTCP = _client_tcp_map[cid]
		p.poll()
		var st := p.get_status()
		if st == StreamPeerTCP.STATUS_CONNECTED:
			var avail := p.get_available_bytes()
			if avail > 0:
				var chunk := mini(avail, TCP_CHUNK_SIZE)
				var res := p.get_data(chunk)
				if res[0] == OK and res[1].size() > 0:
					_steam.sendP2PPacket(_host_steam_id, _make_tcp_msg(MSG_TCP_DATA, int(cid), res[1]), P2P_SEND_RELIABLE, CH_TCP)
		elif st == StreamPeerTCP.STATUS_NONE or st == StreamPeerTCP.STATUS_ERROR:
			_steam.sendP2PPacket(_host_steam_id, _make_tcp_msg(MSG_TCP_CLOSE, int(cid)), P2P_SEND_RELIABLE, CH_TCP)
			_client_tcp_map.erase(cid)

	# 5. Steam TCP -> local HTTP connections
	for _i in 64:
		var pkt := _read_p2p(CH_TCP)
		if pkt.is_empty():
			break
		var data: PackedByteArray = pkt.get("data", PackedByteArray())
		if data.size() < 5:
			continue
		var mtype := data[0]
		var cid := data.decode_u32(1)
		if mtype == MSG_TCP_DATA and _client_tcp_map.has(cid):
			var p: StreamPeerTCP = _client_tcp_map[cid]
			p.poll()
			if p.get_status() == StreamPeerTCP.STATUS_CONNECTED:
				p.put_data(data.slice(5))
		elif mtype == MSG_TCP_CLOSE and _client_tcp_map.has(cid):
			_client_tcp_map[cid].disconnect_from_host()
			_client_tcp_map.erase(cid)
