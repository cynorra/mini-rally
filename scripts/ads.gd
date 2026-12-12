extends Node
























signal ad_started
signal ad_finished
signal banner_inset_changed

const _ADMOB_IDS_ANDROID: = {"banner": "ca-app-pub-4674211063760769/7307296211", "interstitial": "ca-app-pub-4674211063760769/7938790950", "rewarded": "ca-app-pub-4674211063760769/1684373795"}
const _ADMOB_IDS_IOS: = {"banner": "ca-app-pub-4674211063760769/8388139679", "interstitial": "ca-app-pub-4674211063760769/4448894665", "rewarded": "ca-app-pub-4674211063760769/6803595263"}
var ADMOB_BANNER_ID: String = ((_ADMOB_IDS_IOS_TEST if AD_TEST_BUILD else _ADMOB_IDS_IOS) if OS.has_feature("ios") else _ADMOB_IDS_ANDROID)["banner"]
var ADMOB_INTERSTITIAL_ID: String = ((_ADMOB_IDS_IOS_TEST if AD_TEST_BUILD else _ADMOB_IDS_IOS) if OS.has_feature("ios") else _ADMOB_IDS_ANDROID)["interstitial"]
var ADMOB_REWARDED_ID: String = ((_ADMOB_IDS_IOS_TEST if AD_TEST_BUILD else _ADMOB_IDS_IOS) if OS.has_feature("ios") else _ADMOB_IDS_ANDROID)["rewarded"]
const MIN_SECONDS_BETWEEN_INTERSTITIALS: = 90.0

# TEMPORARY, TestFlight only: Google's sample ad units and an on-screen status line.
# Must be false in any build submitted to the App Store.
const AD_TEST_BUILD: = true
const _ADMOB_IDS_IOS_TEST: = {"banner": "ca-app-pub-3940256099942544/2934735716", "interstitial": "ca-app-pub-3940256099942544/4411468910", "rewarded": "ca-app-pub-3940256099942544/1712485313"}
var _started_by: = "-"
var _ad_errors: = {}

var provider: = "stub"
var test_force: = false
var _last_interstitial: = -30.0
var _busy: = false
var _js_cb_done = null
var _js_cb_sdk = null

var _gm_finish: Callable = Callable()
var _gm_seen_pause: = false
var _gm_was_paused: = false
var _gm_paused_by_ad: = false
const GM_REWARDED_WAIT: = 20.0
const GM_INTERSTITIAL_WAIT: = 8.0
const GD_INTERSTITIAL_WAIT: = 12.0
const GM_MAX_AD_TIME: = 75.0
const GPX_MAX_AD_TIME: = 150.0

func _ready() -> void :
	process_mode = Node.PROCESS_MODE_ALWAYS
	if OS.has_feature("web"):

		var p = JavaScriptBridge.eval("(window.CrazyGames && window.CrazyGames.SDK) ? 'crazygames' : ((window.__ttrSdk && window.__ttrSdk.provider) ? String(window.__ttrSdk.provider) : 'none')", true)
		provider = str(p)
		if OS.has_feature("crazygames"): provider = "none"
		if provider == "crazygames":
			JavaScriptBridge.eval("window.CrazyGames.SDK.init && window.CrazyGames.SDK.init()", true)
		elif provider in ["gm", "gd", "gpx"]:
			_js_cb_sdk = JavaScriptBridge.create_callback(_on_gm_event)
			JavaScriptBridge.get_interface("window").set("_ttrOnSdk", _js_cb_sdk)
			if bool(JavaScriptBridge.eval("!!(window.__ttrSdk && window.__ttrSdk.adPlaying)", true)): _gm_pause()
		_js_cb_hold = JavaScriptBridge.create_callback(_on_js_hold)
		JavaScriptBridge.get_interface("window").set("_ttrOnHold", _js_cb_hold)
		var early = JavaScriptBridge.eval("JSON.stringify(window.__ttrHolds || {})", true)
		var ed = JSON.parse_string(str(early)) if early != null else null
		if ed is Dictionary:
			for k in ed.keys(): if bool(ed[k]): set_hold(str(k), true)
		if Game.autotest and provider == "none" and not str(JavaScriptBridge.eval("location.search", true)).contains("mode=adtest") and not str(JavaScriptBridge.eval("location.search", true)).contains("realads"): provider = "stub"
	elif (OS.has_feature("android") or OS.has_feature("ios")) and Engine.has_singleton("PoingGodotAdMob"):
		provider = "admob"
	elif OS.has_feature("android") or OS.has_feature("ios"):
		provider = "none"
	print("[Ads] provider = ", provider)
	if provider == "admob": _admob_init()


func sdk_available() -> bool:
	match provider:
		"gm", "gd", "gpx": return bool(JavaScriptBridge.eval("!!(window.__ttrSdk && window.__ttrSdk.available && window.__ttrSdk.available())", true))
		"crazygames", "admob", "stub": return true
	return false


func rewarded_ready() -> bool:
	match provider:
		"admob": return _rv_ad != null
		"gd":
			if bool(JavaScriptBridge.eval("!!(window.__ttrSdk && window.__ttrSdk.rewardedReady)", true)): return true
			JavaScriptBridge.eval("window.__ttrPreloadRewarded && window.__ttrPreloadRewarded()", true)
			return false
	return true


func rewarded_gated() -> bool: return provider == "gd"

func ads_enabled() -> bool:
	return not bool(Game.data.get("remove_ads", false))


func gameplay_start() -> void :
	if provider == "crazygames": JavaScriptBridge.eval("window.CrazyGames.SDK.game.gameplayStart()", true)
func gameplay_stop() -> void :
	if provider == "crazygames": JavaScriptBridge.eval("window.CrazyGames.SDK.game.gameplayStop()", true)


func report_progress(level: int, score: int, happy: bool) -> void :
	if provider == "gpx": JavaScriptBridge.eval("window.__ttrProgress && window.__ttrProgress(%d, %d, %s)" % [level, score, "true" if happy else "false"], true)


func show_interstitial(done: Callable) -> void :
	var now: = Time.get_ticks_msec() / 1000.0

	var cooldown: = 0.0 if provider in ["gd", "gpx"] else MIN_SECONDS_BETWEEN_INTERSTITIALS
	if not ads_enabled() or _busy or now - _last_interstitial < cooldown or (Game.autotest and not test_force) or not sdk_available():
		done.call();return
	_last_interstitial = now
	_show("midgame", func(_ok): done.call())



func show_rewarded(done: Callable) -> void :
	if _busy or not sdk_available(): done.call(false);return
	_show("rewarded", done)

func _mute(on: bool) -> void :
	AudioServer.set_bus_mute(0, on or bool(Game.data["settings"]["mute"]) or _holds.size() > 0)


var _js_cb_hold = null
var _holds: = {}
var _hold_was_paused: = false
var _hold_opened_menu: = false
signal hold_changed(on: bool)

func _on_js_hold(args) -> void :
	if args.size() < 2: return
	var src: = str(args[0])
	if src == "blur" and Game.autotest and not test_blur: return
	set_hold(src, bool(args[1]))

var test_blur: = false







func _focus_lost() -> void :
	var race = _race()
	if race and race.state == "racing" and not get_tree().paused and not _busy:
		race._toggle_pause("blur")

func is_held() -> bool:
	for k in _holds.keys(): if k != "sound": return true
	return false


func set_hold(src: String, on: bool) -> void :
	if src == "blur":
		if Game.autotest or OS.is_debug_build(): print("[Ads] focus %s" % ("lost" if on else "back"))
		if on: _focus_lost()
		return
	var was: = is_held()
	if on: _holds[src] = true
	else: _holds.erase(src)
	var now: = is_held()
	if Game.autotest or OS.is_debug_build(): print("[Ads] hold %s %s -> held=%s sound_off=%s" % [src, on, now, _holds.has("sound")])
	_mute(_busy)
	if now == was: return
	var race = _race()
	if now:
		_hold_opened_menu = false
		if race and race.state == "racing" and not get_tree().paused:
			race._toggle_pause("hold");_hold_opened_menu = true
		elif race and get_tree().paused and race.pause_layer.visible and race.pause_by == "blur":


			race.pause_by = "hold";_hold_opened_menu = true
		else:
			_hold_was_paused = get_tree().paused
			get_tree().paused = true
	else:
		if _hold_opened_menu:

			if src == "portal" and race and is_instance_valid(race) and get_tree().paused and race.pause_layer.visible and race.pause_by != "player": race._toggle_pause("hold")
		elif not _gm_paused_by_ad:
			get_tree().paused = _hold_was_paused
		_hold_opened_menu = false
	hold_changed.emit(now)

func _race():
	var sc: = get_tree().current_scene
	if sc and "race" in sc and sc.race and is_instance_valid(sc.race): return sc.race
	return null

func _show(kind: String, done: Callable) -> void :
	_busy = true
	_admob_sync_banner()
	ad_started.emit()
	_mute(true)
	var finish: = func(ok: bool):
		_busy = false
		_admob_sync_banner()
		_mute(false)
		ad_finished.emit()
		done.call(ok)
	match provider:
		"crazygames":
			_js_cb_done = JavaScriptBridge.create_callback( func(args): finish.call(str(args[0]) == "ok"))
			JavaScriptBridge.get_interface("window").set("_ttrAdDone", _js_cb_done)
			JavaScriptBridge.eval("window.CrazyGames.SDK.ad.requestAd('%s', {adFinished: () => window._ttrAdDone('ok'), adError: () => window._ttrAdDone('err')})" % kind, true)
		"gm":
			_gm_show(kind, finish)
		"gd", "gpx":
			_gd_show(kind, finish)
		"admob":
			_admob_show(kind, finish)
		_:
			_stub_overlay(kind, finish)

var _gm_token: = 0
var _gm_error: = false
var _loading: CanvasLayer



func _gm_show(kind: String, finish: Callable) -> void :
	_gm_finish = finish;_gm_seen_pause = false;_gm_error = false
	var token: = Time.get_ticks_msec();_gm_token = token
	var wait_s: = GM_REWARDED_WAIT if kind == "rewarded" else GM_INTERSTITIAL_WAIT
	var t0: = Time.get_ticks_msec() / 1000.0
	_loading_show( func(): if _gm_token == token: print("[Ads] cancelled by player");_gm_end(false))
	while not sdk_available():
		var failed: = bool(JavaScriptBridge.eval("!!(window.__ttrSdk && window.__ttrSdk.failed)", true))
		if failed or Time.get_ticks_msec() / 1000.0 - t0 > wait_s or _gm_token != token: break
		await get_tree().create_timer(0.25, true, false, true).timeout
	if _gm_token != token: return
	if not sdk_available(): print("[Ads] SDK not available");_gm_end(false);return
	if not bool(JavaScriptBridge.eval("window.__ttrShowAd ? window.__ttrShowAd() : false", true)): _gm_end(false);return
	var left: float = max(3.0, wait_s - (Time.get_ticks_msec() / 1000.0 - t0))
	get_tree().create_timer(left, true, false, true).timeout.connect( func():
		if _gm_token == token and not _gm_seen_pause: print("[Ads] no ad within %.0f s" % wait_s);_gm_end(false))
	get_tree().create_timer(GM_MAX_AD_TIME, true, false, true).timeout.connect( func():
		if _gm_token == token: _gm_resume();_gm_end(true))

var _gd_rewarded: = false
var _gd_kind: = ""



func _gd_show(kind: String, finish: Callable) -> void :
	_gm_finish = finish;_gm_seen_pause = false;_gm_error = false;_gd_rewarded = false;_gd_kind = kind
	var token: = Time.get_ticks_msec();_gm_token = token
	var wait_s: = GM_REWARDED_WAIT if kind == "rewarded" else GD_INTERSTITIAL_WAIT
	var t0: = Time.get_ticks_msec() / 1000.0
	var cancel: = func(): if _gm_token == token: print("[Ads] cancelled by player");JavaScriptBridge.eval("window.__ttrSdk && window.__ttrSdk.cancel && window.__ttrSdk.cancel()", true);_gm_end(false)
	if kind == "rewarded": _loading_show(cancel)
	else: get_tree().create_timer(1.0, true, false, true).timeout.connect( func(): if _gm_token == token and not _gm_seen_pause: _loading_show(cancel))
	while not sdk_available():
		var failed: = bool(JavaScriptBridge.eval("!!(window.__ttrSdk && window.__ttrSdk.failed)", true))
		if failed or Time.get_ticks_msec() / 1000.0 - t0 > wait_s or _gm_token != token: break
		await get_tree().create_timer(0.25, true, false, true).timeout
	if _gm_token != token: return
	if not sdk_available(): print("[Ads] SDK not available");_gm_end(false);return
	if not bool(JavaScriptBridge.eval("window.__ttrShowAd ? window.__ttrShowAd('%s') : false" % ("rewarded" if kind == "rewarded" else "interstitial"), true)): _gm_end(false);return
	var left: float = max(3.0, wait_s - (Time.get_ticks_msec() / 1000.0 - t0))
	get_tree().create_timer(left, true, false, true).timeout.connect( func():
		if _gm_token == token and not _gm_seen_pause: print("[Ads] no ad within %.0f s" % wait_s);JavaScriptBridge.eval("window.__ttrSdk && window.__ttrSdk.cancel && window.__ttrSdk.cancel()", true);_gm_resume();_gm_end(false))
	get_tree().create_timer(GPX_MAX_AD_TIME if provider == "gpx" else GM_MAX_AD_TIME, true, false, true).timeout.connect( func():
		if _gm_token == token: _gm_resume();_gm_end(_gd_ok()))

func _gd_ok() -> bool:
	return _gd_rewarded if _gd_kind == "rewarded" else (_gm_seen_pause and not _gm_error)

func _on_gd_event(ev: String) -> void :
	var token: = _gm_token
	match ev:
		"pause":
			_gm_seen_pause = true;_gm_pause()
			if provider == "gpx":
				if not (_loading and is_instance_valid(_loading)): _loading_show( func(): pass)
				_loading_ad_running()
			else: _loading_hide()
		"reward": _gd_rewarded = true
		"start":
			_gm_resume()

			get_tree().create_timer(2.0, true, false, true).timeout.connect( func(): if _gm_token == token and _gm_finish.is_valid(): _gm_end(_gd_ok()))
		"done": _gm_resume(); if _gm_finish.is_valid(): _gm_end(_gd_ok())
		"skip", "error":
			if ev == "error": _gm_error = true
			_gm_resume()
			if _gm_finish.is_valid(): _gm_end(_gd_ok() if _gd_kind == "rewarded" else false)

func _loading_show(on_cancel: Callable) -> void :
	_loading_hide()
	_loading = CanvasLayer.new();_loading.layer = 99;_loading.process_mode = Node.PROCESS_MODE_ALWAYS;_loading.name = "AdLoading"
	var bg: = ColorRect.new();bg.color = Color(0.02, 0.03, 0.08, 0.72);bg.set_anchors_preset(Control.PRESET_FULL_RECT);bg.theme = UI.make_theme()
	_loading.add_child(bg)
	var p: = UI.panel(); var v: = UI.vbox(14);p.add_child(v)
	var l: = UI.label(tr("Loading ad…"), 30, Color(1, 0.82, 0.3));l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER;l.custom_minimum_size.x = 340;v.add_child(l)
	var spin: = Control.new();spin.custom_minimum_size = Vector2(60, 60);spin.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	spin.draw.connect( func():
		var a: = Time.get_ticks_msec() / 1000.0 * 5.0
		spin.draw_arc(Vector2(30, 30), 22, a, a + PI * 1.4, 32, Color(1, 0.82, 0.3), 6.0, true)
		spin.queue_redraw())
	v.add_child(spin)
	var c: = UI.button("CANCEL", on_cancel, 20, 180, "grey");c.name = "AdCancel";c.size_flags_horizontal = Control.SIZE_SHRINK_CENTER;v.add_child(c)
	bg.add_child(UI.center(p))
	get_tree().root.add_child(_loading)

func _loading_ad_running() -> void :
	var c: = _loading.find_child("AdCancel", true, false)
	if c: c.visible = false

func _loading_hide() -> void :
	if _loading and is_instance_valid(_loading): _loading.queue_free()
	_loading = null

func _on_gm_event(args) -> void :
	var ev: = str(args[0]) if args.size() > 0 else ""
	if Game.autotest or OS.is_debug_build(): print("[Ads] %s event %s" % [provider, ev])
	if provider == "gd" or provider == "gpx": _on_gd_event(ev);return
	match ev:
		"pause": _gm_seen_pause = true;_loading_hide();_gm_pause()
		"start":
			_gm_resume()
			if _gm_finish.is_valid(): _gm_end(_gm_seen_pause and not _gm_error)
		"error":
			_gm_error = true
			_gm_resume()
			if _gm_finish.is_valid(): _gm_end(false)


func _gm_pause() -> void :
	if _gm_paused_by_ad: return
	_gm_paused_by_ad = true
	_gm_was_paused = get_tree().paused
	get_tree().paused = true
	_mute(true)


func _gm_resume() -> void :
	if not _gm_paused_by_ad: _mute(_busy);return
	_gm_paused_by_ad = false
	get_tree().paused = _gm_was_paused or is_held()
	_mute(false)

func _gm_end(ok: bool) -> void :
	_gm_token = 0
	_loading_hide()
	var f: = _gm_finish;_gm_finish = Callable()
	if f.is_valid(): f.call(ok)

func _stub_overlay(kind: String, finish: Callable) -> void :
	var layer: = CanvasLayer.new();layer.layer = 100
	var bg: = ColorRect.new();bg.color = Color(0, 0, 0, 0.85);bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	var l: = Label.new();l.text = "[ AD PLACEHOLDER: %s ]\n(stub provider)" % kind
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER;l.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	l.set_anchors_preset(Control.PRESET_FULL_RECT);l.add_theme_font_size_override("font_size", 32)
	bg.add_child(l);layer.add_child(bg);get_tree().root.add_child(layer)
	layer.process_mode = Node.PROCESS_MODE_ALWAYS
	await get_tree().create_timer(1.2, true, false, true).timeout
	layer.queue_free()
	finish.call(true)


# ---------------------------------------------------------------------------
# AdMob (Android + iOS) via the Poing AdMob plugin: UMP consent, init, preload, show.
# ---------------------------------------------------------------------------
const ADMOB_SHOW_TIMEOUT: = 120.0

var _admob_ready: = false
var _admob_initializing: = false
var _admob_sdk_started: = false
var _admob_sdk_ready: = false
var _banner_view: AdView = null
var _banner_loaded: = false
var _banner_loading: = false
var _banner_want_visible: = false
var _banner_shown: = false
var _iv_ad: InterstitialAd = null
var _rv_ad: RewardedAd = null
var _iv_loading: = false
var _rv_loading: = false
var _admob_token: = 0


func set_banner_visible(vis: bool) -> void :
	_banner_want_visible = vis and ads_enabled() and not Game.autotest
	_admob_sync_banner()


# Height (viewport units) menus must keep free at the top so the native banner covers nothing.
# Reserved before the ad loads, so buttons never move under the player's finger.
func banner_inset() -> float:
	if provider != "admob" or not ads_enabled() or Game.autotest: return 0.0
	var h: = 100.0
	if _banner_view != null and _banner_loaded:
		var win: = float(DisplayServer.window_get_size().y)
		var px: = float(_banner_view.get_height_in_pixels())
		if px > 0.0 and win > 0.0: h = px * get_viewport().get_visible_rect().size.y / win
	return clampf(ceilf(h) + 4.0, 60.0, 140.0)


var _consent_answered: = false


func privacy_options_required() -> bool:
	return provider == "admob" and UserMessagingPlatform.consent_information.get_privacy_options_requirement_status() == ConsentInformation.PrivacyOptionsRequirementStatus.REQUIRED


func show_privacy_options() -> void :
	if provider == "admob": UserMessagingPlatform.show_privacy_options_form()


func ad_status() -> String:
	if provider != "admob": return "ads: provider=%s" % provider
	var info: = UserMessagingPlatform.consent_information
	return "ads: consent=%d answered=%s start=%s ready=%s banner=%s rewarded=%s %s" % [info.get_consent_status(), _consent_answered, _started_by, _admob_sdk_ready, _banner_loaded, _rv_ad != null, str(_ad_errors)]


# If the consent form closes without its callback reaching us, start once consent is no longer required.
func _watch_consent() -> void :
	while not _admob_sdk_started:
		await get_tree().create_timer(2.0, true, false, true).timeout
		if not _admob_sdk_started and _consent_answered and UserMessagingPlatform.consent_information.get_consent_status() != ConsentInformation.ConsentStatus.REQUIRED:
			_started_by = "watch"
			_admob_start()


func _admob_init() -> void :
	if _admob_ready or _admob_initializing: return
	_admob_initializing = true
	var params: = ConsentRequestParameters.new()
	params.tag_for_under_age_of_consent = false
	UserMessagingPlatform.consent_information.update(params, _on_consent_updated, _on_consent_error)
	get_tree().create_timer(5.0, true, false, true).timeout.connect( func():
		# Only when UMP never answered. While its form is open, no ad may be requested.
		if not _admob_sdk_started and not _consent_answered:
			print("[Ads] UMP consent timeout fallback -> starting AdMob")
			_started_by = "timeout"
			_admob_start())
	_watch_consent()


func _on_consent_updated() -> void :
	_consent_answered = true
	var info = UserMessagingPlatform.consent_information
	if info.get_consent_status() == ConsentInformation.ConsentStatus.REQUIRED and info.get_is_consent_form_available():
		UserMessagingPlatform.load_consent_form(_on_consent_form_loaded, _on_consent_error)
	else:
		_admob_start()


func _on_consent_form_loaded(form: ConsentForm) -> void :
	form.show(_on_consent_form_closed)


func _on_consent_form_closed(_err: FormError) -> void :
	if not _admob_sdk_started: _started_by = "form"
	_admob_start()


func _on_consent_error(_err: FormError) -> void :
	_admob_start()


func _admob_start() -> void :
	if _admob_sdk_started: return
	_admob_sdk_started = true
	# The game is rated 4+: general-audience ads only.
	var config: = RequestConfiguration.new()
	config.max_ad_content_rating = RequestConfiguration.MAX_AD_CONTENT_RATING_G
	MobileAds.set_request_configuration(config)
	var init_listener: = OnInitializationCompleteListener.new()
	init_listener.on_initialization_complete = func(_status):
		_admob_on_sdk_ready()
	MobileAds.initialize(init_listener)
	get_tree().create_timer(4.0, true, false, true).timeout.connect( func():
		if not _admob_sdk_ready:
			_admob_on_sdk_ready())


func _admob_on_sdk_ready() -> void :
	if _admob_sdk_ready: return
	_admob_sdk_ready = true
	_admob_ready = true
	_admob_sync_banner()
	_admob_load_interstitial()
	_admob_load_rewarded()


func _admob_load_banner() -> void :
	if provider != "admob" or not _admob_ready or not ads_enabled() or Game.autotest: return
	if not _banner_want_visible or _busy: return
	if _banner_view != null or _banner_loading: return
	_banner_loading = true
	_banner_loaded = false
	var ad_size: AdSize = AdSize.get_current_orientation_anchored_adaptive_banner_ad_size(AdSize.FULL_WIDTH)
	if ad_size == null or ad_size.width <= 0 or ad_size.height <= 0:
		ad_size = AdSize.BANNER
	_banner_view = AdView.new(ADMOB_BANNER_ID, ad_size, AdPosition.TOP)
	var listener: = AdListener.new()
	listener.on_ad_loaded = func():
		_banner_loading = false
		_banner_loaded = true
		_banner_shown = true
		_admob_sync_banner()
		banner_inset_changed.emit()
	listener.on_ad_failed_to_load = func(err: LoadAdError):
		_banner_loading = false
		_banner_loaded = false
		_banner_shown = false
		print("[Ads] banner load failed: ", err.message)
		_ad_errors["banner"] = err.message
		if _banner_view != null:
			_banner_view.destroy()
			_banner_view = null
		get_tree().create_timer(25.0, true, false, true).timeout.connect(_admob_load_banner)
	_banner_view.ad_listener = listener
	_banner_shown = false
	_banner_view.load_ad(AdRequest.new())


func _admob_sync_banner() -> void :
	if provider != "admob": return
	if not ads_enabled():
		if _banner_view != null:
			_banner_view.hide()
			_banner_view.destroy()
			_banner_view = null
			_banner_loaded = false
			_banner_loading = false
			_banner_shown = false
		return
	var should_show: = _banner_want_visible and not _busy
	if should_show and _admob_ready and _banner_view == null and not _banner_loading:
		_admob_load_banner()
		return
	if _banner_view == null or not _banner_loaded: return
	if should_show and not _banner_shown:
		_banner_view.show()
		_banner_shown = true
	elif not should_show and _banner_shown:
		_banner_view.hide()
		_banner_shown = false


func _admob_load_interstitial() -> void :
	if _iv_ad != null or _iv_loading or not _admob_ready: return
	_iv_loading = true
	var cb: = InterstitialAdLoadCallback.new()
	cb.on_ad_loaded = func(ad: InterstitialAd):
		_iv_loading = false
		_iv_ad = ad
	cb.on_ad_failed_to_load = func(err: LoadAdError):
		_iv_loading = false
		print("[Ads] interstitial load failed: ", err.message)
		get_tree().create_timer(25.0, true, false, true).timeout.connect(_admob_load_interstitial)
	InterstitialAdLoader.new().load(ADMOB_INTERSTITIAL_ID, AdRequest.new(), cb)


func _admob_load_rewarded() -> void :
	if _rv_ad != null or _rv_loading or not _admob_ready: return
	_rv_loading = true
	var cb: = RewardedAdLoadCallback.new()
	cb.on_ad_loaded = func(ad: RewardedAd):
		_rv_loading = false
		_rv_ad = ad
	cb.on_ad_failed_to_load = func(err: LoadAdError):
		_rv_loading = false
		print("[Ads] rewarded load failed: ", err.message)
		_ad_errors["rewarded"] = err.message
		get_tree().create_timer(25.0, true, false, true).timeout.connect(_admob_load_rewarded)
	RewardedAdLoader.new().load(ADMOB_REWARDED_ID, AdRequest.new(), cb)


func _admob_show(kind: String, finish: Callable) -> void :
	if kind == "rewarded": _admob_show_rewarded(finish)
	else: _admob_show_interstitial(finish)


func _admob_after(rewarded: bool, was_paused: bool) -> void :
	get_tree().paused = was_paused
	if rewarded: _admob_load_rewarded()
	else: _admob_load_interstitial()


func _admob_show_interstitial(finish: Callable) -> void :
	var iv: InterstitialAd = _iv_ad
	if iv == null:
		_admob_load_interstitial()
		finish.call(false)
		return
	_iv_ad = null
	var token: = Time.get_ticks_msec()
	_admob_token = token
	var was_paused: = get_tree().paused
	var done: = [false]
	var end: = func():
		if done[0]: return
		done[0] = true
		iv.destroy()
		_admob_after(false, was_paused)
		finish.call(true)

	var content: = FullScreenContentCallback.new()
	content.on_ad_showed_full_screen_content = func(): get_tree().paused = true
	content.on_ad_dismissed_full_screen_content = func(): end.call()
	content.on_ad_failed_to_show_full_screen_content = func(err: AdError):
		print("[Ads] interstitial show failed: ", err.message)
		end.call()
	iv.full_screen_content_callback = content

	var on_timeout: = func(): if _admob_token == token: end.call()
	get_tree().create_timer(ADMOB_SHOW_TIMEOUT, true, false, true).timeout.connect(on_timeout)
	iv.show()


func _admob_show_rewarded(finish: Callable) -> void :
	var rv: RewardedAd = _rv_ad
	if rv == null:
		_admob_load_rewarded()
		finish.call(false)
		return
	_rv_ad = null
	var token: = Time.get_ticks_msec()
	_admob_token = token
	var was_paused: = get_tree().paused
	var earned: = [false]
	var done: = [false]
	var end: = func():
		if done[0]: return
		done[0] = true
		rv.destroy()
		_admob_after(true, was_paused)
		finish.call(earned[0])

	var content: = FullScreenContentCallback.new()
	content.on_ad_showed_full_screen_content = func(): get_tree().paused = true
	content.on_ad_dismissed_full_screen_content = func(): end.call()
	content.on_ad_failed_to_show_full_screen_content = func(err: AdError):
		print("[Ads] rewarded show failed: ", err.message)
		end.call()
	rv.full_screen_content_callback = content

	var on_timeout: = func(): if _admob_token == token: end.call()
	get_tree().create_timer(ADMOB_SHOW_TIMEOUT, true, false, true).timeout.connect(on_timeout)

	var listener: = OnUserEarnedRewardListener.new()
	listener.on_user_earned_reward = func(_item: RewardedItem): earned[0] = true
	rv.show(listener)
