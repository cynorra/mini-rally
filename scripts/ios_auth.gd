extends Node
# iOS counterpart of the Android MiniRallyAuth plugin: same signals and methods, same
# Firebase project and Firestore layout, but through the Firebase REST API (no iOS SDK).
# The Apple / Google sheets are opened by ios/native/MiniRallyAuth.m, see that file.

signal signed_in(uid: String, name: String, email: String)
signal sign_in_failed(err: String)
signal signed_out
signal account_deleted
signal delete_failed(err: String)
signal leaderboard_loaded(track_id: String, entries_json: String)

# Public client identifiers from GoogleService-Info.plist (not secrets).
const API_KEY: = "AIzaSyDFhrllkmRAa_-uL3hWz_z8mJGX67qe0CI"
const CLIENT_ID: = "1003686518705-o35brghjm5fdja367fkdsu2478fa32ud.apps.googleusercontent.com"
const URL_SCHEME: = "com.googleusercontent.apps.1003686518705-o35brghjm5fdja367fkdsu2478fa32ud"
const BUNDLE_ID: = "com.cynorra.apexminirally"
const DB_NAME: = "projects/mini-rally-game/databases/(default)/documents"
const FIRESTORE: = "https://firestore.googleapis.com/v1/" + DB_NAME
const IDENTITY: = "https://identitytoolkit.googleapis.com/v1/accounts:"

const SESSION_PATH: = "user://ios_auth_session.json"
const REQUEST_PATH: = "user://ios_auth_request.json"
const RESPONSE_PATH: = "user://ios_auth_response.json"

const ALL_TRACKS: Array[String] = [
	"pine_loop", "tent_town", "zigzag", "lakeside", "canyon", "esses", "hairpin",
	"chicane", "twin", "grand", "desert_speedway", "neon_velocity", "apex_summit",
]

var _session: Dictionary = {}
var _id_token: = ""
var _id_token_expires: = 0.0
var _request_id: = 0


func _init() -> void :
	if FileAccess.file_exists(SESSION_PATH):
		var parsed = JSON.parse_string(FileAccess.get_file_as_string(SESSION_PATH))
		if parsed is Dictionary:
			_session = parsed


# The leaderboard is public: it never shows account names or e-mail addresses.
static func nickname(user_id: String) -> String:
	return "Racer-%04d" % (user_id.hash() % 10000)


func get_current_user() -> String:
	if _session.is_empty():
		return JSON.stringify({"signed_in": false})
	return JSON.stringify({"signed_in": true, "uid": _session.get("uid", ""),
		"name": nickname(String(_session.get("uid", ""))), "email": _session.get("email", "")})


# --- sign in -------------------------------------------------------------

func sign_in_apple() -> void :
	var raw_nonce: = _random_token()
	var res: Dictionary = await _native({"action": "apple", "nonce": raw_nonce.sha256_text()})
	if not _native_ok(res):
		return
	var post: = "id_token=%s&providerId=apple.com&nonce=%s" % [String(res.get("id_token", "")).uri_encode(), raw_nonce]
	await _sign_in_with_idp(post)


func sign_in_google() -> void :
	var verifier: = _random_token()
	var state: = _random_token()
	var redirect: = URL_SCHEME + ":/oauthredirect"
	var url: = "https://accounts.google.com/o/oauth2/v2/auth?" + _form({
		"client_id": CLIENT_ID, "redirect_uri": redirect, "response_type": "code",
		"scope": "openid email profile", "state": state,
		"code_challenge": _base64url(verifier.sha256_buffer()), "code_challenge_method": "S256",
	})
	var res: Dictionary = await _native({"action": "web", "url": url, "scheme": URL_SCHEME})
	if not _native_ok(res):
		return
	var query: = _query_of(String(res.get("callback_url", "")))
	if query.get("state", "") != state or not query.has("code"):
		sign_in_failed.emit("Google Sign-In was not completed")
		return
	var token: Dictionary = await _http("https://oauth2.googleapis.com/token", HTTPClient.METHOD_POST,
		["Content-Type: application/x-www-form-urlencoded"], _form({
			"client_id": CLIENT_ID, "code": query["code"], "code_verifier": verifier,
			"grant_type": "authorization_code", "redirect_uri": redirect,
		}))
	if token.code != 200 or not token.data.has("id_token"):
		sign_in_failed.emit(_error_text(token, "Google Sign-In failed"))
		return
	await _sign_in_with_idp("id_token=%s&providerId=google.com" % String(token.data["id_token"]).uri_encode())


func sign_in_email(email: String, password: String) -> void :
	if email.strip_edges() == "" or password == "":
		sign_in_failed.emit("Email and password required")
		return
	var res: Dictionary = await _identity("signInWithPassword",
		{"email": email.strip_edges(), "password": password, "returnSecureToken": true})
	if res.code != 200:
		sign_in_failed.emit(_error_text(res, "Email sign-in failed"))
		return
	await _finish_sign_in(res.data)


func _sign_in_with_idp(post_body: String) -> void :
	var res: Dictionary = await _identity("signInWithIdp", {
		"postBody": post_body, "requestUri": "http://localhost",
		"returnSecureToken": true, "returnIdpCredential": true,
	})
	if res.code != 200 or not res.data.has("idToken"):
		sign_in_failed.emit(_error_text(res, "Firebase auth failed"))
		return
	await _finish_sign_in(res.data)


func _finish_sign_in(data: Dictionary) -> void :
	var user_name: = nickname(String(data["localId"]))
	_id_token = String(data["idToken"])
	_id_token_expires = Time.get_unix_time_from_system() + float(data.get("expiresIn", "3600")) - 60.0
	_session = {"uid": String(data["localId"]), "name": user_name, "email": String(data.get("email", "")),
		"refresh_token": String(data["refreshToken"]), "signed_in_at": Time.get_unix_time_from_system()}
	_save_session()
	await _write_doc("users/" + _session["uid"],
		{"name": _str(user_name), "email": _str(_session["email"])}, "last_login")
	signed_in.emit(_session["uid"], user_name, _session["email"])


func sign_out() -> void :
	_clear_session()
	signed_out.emit()


func delete_account() -> void :
	if _session.is_empty():
		account_deleted.emit()
		return
	var token: String = await _fresh_token()
	if token == "":
		delete_failed.emit("Please sign in again to delete your account")
		return
	var uid: = String(_session["uid"])
	var apple_code: = ""
	if await _is_apple_account(token):
		# Apple asks for its access to be revoked with the account, which needs a fresh
		# Apple confirmation. That also makes the Firebase sign-in recent enough to delete.
		var raw_nonce: = _random_token()
		var apple: Dictionary = await _native({"action": "apple", "nonce": raw_nonce.sha256_text()})
		if not apple.get("ok", false):
			delete_failed.emit("Account was not deleted: Apple confirmation was not completed")
			return
		var again: Dictionary = await _identity("signInWithIdp", {
			"postBody": "id_token=%s&providerId=apple.com&nonce=%s" % [String(apple.get("id_token", "")).uri_encode(), raw_nonce],
			"requestUri": "http://localhost", "returnSecureToken": true,
		})
		if again.code != 200 or String(again.data.get("localId", "")) != uid:
			delete_failed.emit("Account was not deleted: confirm with the same Apple ID")
			return
		token = String(again.data["idToken"])
		apple_code = String(apple.get("auth_code", ""))
	elif Time.get_unix_time_from_system() - float(_session.get("signed_in_at", 0.0)) > 240.0:
		# Firebase only deletes recently signed-in accounts. Check before removing any data.
		delete_failed.emit("Please sign out, sign in again, then delete your account")
		return
	var auth_header: = ["Authorization: Bearer " + token]
	for track_id in ALL_TRACKS:
		await _http("%s/leaderboards/%s/entries/%s" % [FIRESTORE, track_id, uid], HTTPClient.METHOD_DELETE, auth_header)
	await _http("%s/users/%s" % [FIRESTORE, uid], HTTPClient.METHOD_DELETE, auth_header)
	if apple_code != "":
		var revoked: Dictionary = await _http("https://identitytoolkit.googleapis.com/v2/accounts:revokeToken?key=" + API_KEY,
			HTTPClient.METHOD_POST, ["Content-Type: application/json"],
			JSON.stringify({"providerId": "apple.com", "tokenType": "3", "token": apple_code, "idToken": token}))
		# The account is deleted either way; a failed revoke must not keep the user's data.
		if revoked.code != 200:
			push_warning("[iOSAuth] Apple revoke failed: " + _error_text(revoked, str(revoked.code)))
	var res: Dictionary = await _identity("delete", {"idToken": token})
	if res.code != 200:
		delete_failed.emit(_error_text(res, "Delete failed"))
		return
	_clear_session()
	account_deleted.emit()


func _is_apple_account(token: String) -> bool:
	var res: Dictionary = await _identity("lookup", {"idToken": token})
	for user in res.data.get("users", []):
		for info in user.get("providerUserInfo", []):
			if info.get("providerId", "") == "apple.com":
				return true
	return false


# --- leaderboard ---------------------------------------------------------

func submit_score(track_id: String, time_ms: int, car_id: String) -> void :
	if _session.is_empty() or track_id == "" or time_ms <= 0:
		return
	var uid: = String(_session["uid"])
	var user_name: = nickname(uid)
	var path: = "leaderboards/%s/entries/%s" % [track_id, uid]
	var current: Dictionary = await _http(FIRESTORE + "/" + path, HTTPClient.METHOD_GET)
	if current.code == 200:
		var best: = int(current.data.get("fields", {}).get("time_ms", {}).get("integerValue", "0"))
		if best > 0 and best <= time_ms:
			return
	await _write_doc(path, {"uid": _str(uid), "name": _str(user_name),
		"time_ms": {"integerValue": str(time_ms)}, "car": _str(car_id)}, "updated_at")


func fetch_leaderboard(track_id: String, limit: int) -> void :
	var res: Dictionary = await _http("%s/leaderboards/%s:runQuery" % [FIRESTORE, track_id], HTTPClient.METHOD_POST,
		["Content-Type: application/json"], JSON.stringify({"structuredQuery": {
			"from": [{"collectionId": "entries"}],
			"orderBy": [{"field": {"fieldPath": "time_ms"}, "direction": "ASCENDING"}],
			"limit": clampi(limit, 1, 50),
		}}))
	var entries: Array = []
	if res.code == 200 and res.list is Array:
		for row in res.list:
			if not (row is Dictionary and row.has("document")):
				continue
			var fields: Dictionary = row["document"].get("fields", {})
			entries.append({
				"uid": String(row["document"].get("name", "")).get_file(),
				"name": fields.get("name", {}).get("stringValue", "Racer"),
				"time_ms": int(fields.get("time_ms", {}).get("integerValue", "0")),
				"car": fields.get("car", {}).get("stringValue", "yellow"),
			})
	leaderboard_loaded.emit(track_id, JSON.stringify(entries))


# --- plumbing ------------------------------------------------------------

func _write_doc(path: String, fields: Dictionary, timestamp_field: String) -> void :
	var token: String = await _fresh_token()
	if token == "":
		return
	var res: Dictionary = await _http(FIRESTORE + ":commit", HTTPClient.METHOD_POST,
		["Content-Type: application/json", "Authorization: Bearer " + token],
		JSON.stringify({"writes": [{
			"update": {"name": DB_NAME + "/" + path, "fields": fields},
			"updateTransforms": [{"fieldPath": timestamp_field, "setToServerValue": "REQUEST_TIME"}],
		}]}))
	if res.code != 200:
		push_warning("[iOSAuth] write %s failed: %s" % [path, _error_text(res, str(res.code))])


func _fresh_token() -> String:
	if _id_token != "" and Time.get_unix_time_from_system() < _id_token_expires:
		return _id_token
	if _session.is_empty():
		return ""
	var res: Dictionary = await _http("https://securetoken.googleapis.com/v1/token?key=" + API_KEY,
		HTTPClient.METHOD_POST, ["Content-Type: application/x-www-form-urlencoded"],
		_form({"grant_type": "refresh_token", "refresh_token": _session.get("refresh_token", "")}))
	if res.code != 200:
		# The account was removed or the token revoked: drop the local session.
		if res.code == 400:
			sign_out()
		return ""
	_id_token = String(res.data.get("id_token", ""))
	_id_token_expires = Time.get_unix_time_from_system() + float(res.data.get("expires_in", "3600")) - 60.0
	_session["refresh_token"] = String(res.data.get("refresh_token", _session["refresh_token"]))
	_save_session()
	return _id_token


func _identity(method: String, body: Dictionary) -> Dictionary:
	return await _http(IDENTITY + method + "?key=" + API_KEY, HTTPClient.METHOD_POST,
		["Content-Type: application/json"], JSON.stringify(body))


func _http(url: String, method: int, headers: Array = [], body: String = "") -> Dictionary:
	var request: = HTTPRequest.new()
	request.timeout = 20.0
	request.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(request)
	var all_headers: = PackedStringArray(headers)
	all_headers.append("X-Ios-Bundle-Identifier: " + BUNDLE_ID)
	var result: = {"code": 0, "data": {}, "list": null}
	if request.request(url, all_headers, method, body) == OK:
		var response: Array = await request.request_completed
		result.code = response[1] if response[0] == HTTPRequest.RESULT_SUCCESS else 0
		var parsed = JSON.parse_string((response[3] as PackedByteArray).get_string_from_utf8())
		if parsed is Dictionary:
			result.data = parsed
		elif parsed is Array:
			result.list = parsed
	request.queue_free()
	return result


# Hands a request to the native side and waits for its answer.
func _native(request: Dictionary) -> Dictionary:
	_request_id += 1
	var id: = _request_id
	request["id"] = id
	DirAccess.remove_absolute(RESPONSE_PATH)
	var file: = FileAccess.open(REQUEST_PATH, FileAccess.WRITE)
	if file == null:
		return {"ok": false, "error": "Sign-in unavailable"}
	file.store_string(JSON.stringify(request))
	file.close()
	var waited: = 0.0
	while waited < 300.0 and id == _request_id:
		await get_tree().create_timer(0.2).timeout
		waited += 0.2
		if FileAccess.file_exists(RESPONSE_PATH):
			var parsed = JSON.parse_string(FileAccess.get_file_as_string(RESPONSE_PATH))
			if parsed is Dictionary and int(parsed.get("id", 0)) == id:
				DirAccess.remove_absolute(RESPONSE_PATH)
				return parsed
	# Timed out, or replaced by a newer attempt: stay quiet.
	return {"ok": false, "canceled": true}


func _native_ok(res: Dictionary) -> bool:
	if res.get("ok", false):
		return true
	if not res.get("canceled", false):
		sign_in_failed.emit(String(res.get("error", "Sign-in failed")))
	return false


func _save_session() -> void :
	var file: = FileAccess.open(SESSION_PATH, FileAccess.WRITE)
	if file != null:
		file.store_string(JSON.stringify(_session))


func _clear_session() -> void :
	_session = {}
	_id_token = ""
	DirAccess.remove_absolute(SESSION_PATH)


static func _error_text(res: Dictionary, fallback: String) -> String:
	var err = res.data.get("error", null)
	if err is Dictionary:
		return String(err.get("message", fallback))
	if err is String:
		return String(res.data.get("error_description", err))
	return "No internet connection" if res.code == 0 else fallback


static func _str(value: String) -> Dictionary:
	return {"stringValue": value}


static func _form(values: Dictionary) -> String:
	var parts: = PackedStringArray()
	for key in values:
		parts.append("%s=%s" % [key, String(values[key]).uri_encode()])
	return "&".join(parts)


static func _query_of(url: String) -> Dictionary:
	var out: = {}
	var at: = url.find("?")
	if at < 0:
		return out
	for pair in url.substr(at + 1).get_slice("#", 0).split("&", false):
		out[pair.get_slice("=", 0)] = pair.get_slice("=", 1).uri_decode()
	return out


static func _base64url(bytes: PackedByteArray) -> String:
	return Marshalls.raw_to_base64(bytes).replace("+", "-").replace("/", "_").replace("=", "")


static func _random_token() -> String:
	return _base64url(Crypto.new().generate_random_bytes(32))
