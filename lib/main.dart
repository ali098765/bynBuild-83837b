import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

const navy = Color(0xFF081426);
const panel = Color(0xFF10233D);
const cyan = Color(0xFF38C9F5);
const muted = Color(0xFF9EB0C7);


Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const IptvApp());
}

class IptvApp extends StatelessWidget {
  const IptvApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'IPTV Player',
        theme: ThemeData(
          brightness: Brightness.dark,
          scaffoldBackgroundColor: navy,
          colorScheme: const ColorScheme.dark(
            primary: cyan,
            secondary: cyan,
            surface: panel,
          ),
          useMaterial3: true,
          inputDecorationTheme: InputDecorationTheme(
            filled: true,
            fillColor: panel,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: cyan)),
          ),
        ),
        home: const Directionality(textDirection: TextDirection.rtl, child: HomeShell()),
      );
}

class XtreamAccount {
  final String name;
  final String host;
  final String username;
  final String password;

  const XtreamAccount({required this.name, required this.host, required this.username, required this.password});

  Map<String, dynamic> toJson() => {'name': name, 'host': host, 'username': username, 'password': password};
  factory XtreamAccount.fromJson(Map<String, dynamic> json) => XtreamAccount(
        name: (json['name'] ?? 'اشتراكي').toString(),
        host: (json['host'] ?? '').toString(),
        username: (json['username'] ?? '').toString(),
        password: (json['password'] ?? '').toString(),
      );
}

class XtreamService {
  final XtreamAccount account;
  XtreamService(this.account);

  String get base {
    var value = account.host.trim().replaceAll(RegExp(r'/+$'), '');
    value = value.replaceFirst(RegExp(r'/player_api\.php$'), '');
    if (!value.startsWith('http://') && !value.startsWith('https://')) value = 'http://$value';
    return value;
  }
  Uri _api([Map<String, String> extra = const {}]) => Uri.parse('$base/player_api.php').replace(queryParameters: {
        'username': account.username,
        'password': account.password,
        ...extra,
      });

  Future<dynamic> request([Map<String, String> extra = const {}]) async {
    final response = await http.get(_api(extra), headers: {'Accept': 'application/json'}).timeout(const Duration(seconds: 22));
    if (response.statusCode != 200) throw Exception('استجابة السيرفر: ${response.statusCode}');
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  Future<void> verify() async {
    final data = await request();
    if (data is! Map || data['user_info'] == null || '${data['user_info']['auth']}' != '1') {
      throw Exception('بيانات الدخول غير صحيحة أو الاشتراك غير متاح');
    }
  }

  Future<List<Map<String, dynamic>>> liveCategories() => _list('get_live_categories');
  Future<List<Map<String, dynamic>>> liveStreams([String? category]) => _list('get_live_streams', category);
  Future<List<Map<String, dynamic>>> vodCategories() => _list('get_vod_categories');
  Future<List<Map<String, dynamic>>> vodStreams([String? category]) => _list('get_vod_streams', category);
  Future<List<Map<String, dynamic>>> seriesCategories() => _list('get_series_categories');
  Future<List<Map<String, dynamic>>> series([String? category]) => _list('get_series', category);

  Future<List<Map<String, dynamic>>> _list(String action, [String? category]) async {
    final params = <String, String>{'action': action};
    if (category != null && category.isNotEmpty && category != 'all') params['category_id'] = category;
    final data = await request(params);
    if (data is! List) return [];
    return data.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<List<Map<String, dynamic>>> shortEpg(String streamId) async {
    final data = await request({'action': 'get_short_epg', 'stream_id': streamId, 'limit': '2'});
    if (data is Map && data['epg_listings'] is List) {
      return (data['epg_listings'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    }
    return [];
  }

  Future<Map<String, dynamic>> seriesInfo(String id) async {
    final data = await request({'action': 'get_series_info', 'series_id': id});
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  String liveUrl(Map<String, dynamic> item) {
    final id = item['stream_id'];
    final ext = (item['container_extension'] ?? 'ts').toString();
    return '$base/live/${Uri.encodeComponent(account.username)}/${Uri.encodeComponent(account.password)}/$id.$ext';
  }

  String vodUrl(Map<String, dynamic> item) {
    final id = item['stream_id'];
    final ext = (item['container_extension'] ?? 'mp4').toString();
    return '$base/movie/${Uri.encodeComponent(account.username)}/${Uri.encodeComponent(account.password)}/$id.$ext';
  }

  String episodeUrl(Map<String, dynamic> episode) {
    final id = episode['id'] ?? episode['episode_id'];
    final ext = (episode['container_extension'] ?? 'mp4').toString();
    return '$base/series/${Uri.encodeComponent(account.username)}/${Uri.encodeComponent(account.password)}/$id.$ext';
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});
  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  XtreamAccount? account;
  XtreamService? service;
  final List<XtreamAccount> accounts = [];
  final Player player = Player(configuration: const PlayerConfiguration(title: 'IPTV Player', bufferSize: 8 * 1024 * 1024));
  late final VideoController videoController = VideoController(player);
  int tab = 0;
  bool loading = true;
  String? startupError;
  String? lastUrl;
  String? lastName;
  final Set<String> favourites = {};
  final List<Map<String, dynamic>> recent = [];
  bool gridMode = false;
  String playbackProfile = 'low';
  StreamSubscription<String>? playerErrorSubscription;
  StreamSubscription<bool>? playerPlayingSubscription;
  int recoveryAttempts = 0;

  @override
  void initState() {
    super.initState();
    playerErrorSubscription = player.stream.error.listen((message) {
      if (!mounted) return;
      _snack('مشكلة في البث: $message');
      if (lastUrl != null && recoveryAttempts < 2) {
        recoveryAttempts++;
        Future<void>.delayed(const Duration(seconds: 2), () async {
          if (!mounted || lastUrl == null) return;
          try { await player.open(Media(lastUrl!), play: true); await _applyProfile(playbackProfile); } catch (_) {}
        });
      }
    });
    playerPlayingSubscription = player.stream.playing.listen((playing) { if (playing) recoveryAttempts = 0; });
    _restore();
  }

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('account');
    final rawAccounts = prefs.getString('accounts');
    if (rawAccounts != null) {
      try {
        final decodedAccounts = jsonDecode(rawAccounts);
        if (decodedAccounts is List) accounts.addAll(decodedAccounts.whereType<Map>().map((e) => XtreamAccount.fromJson(Map<String, dynamic>.from(e))));
      } catch (_) {}
    }
    final savedFav = prefs.getStringList('favourites') ?? [];
    final savedUrl = prefs.getString('last_url');
    final savedName = prefs.getString('last_name');
    gridMode = prefs.getBool('grid_mode') ?? false;
    playbackProfile = prefs.getString('play_profile') ?? 'low';
    await _applyProfile(playbackProfile);
    if (raw != null) {
      try {
        account = XtreamAccount.fromJson(jsonDecode(raw));
        service = XtreamService(account!);
        if (accounts.isEmpty) accounts.add(account!);
        favourites.addAll(savedFav);
        final rawRecent = prefs.getString('recent_items');
        if (rawRecent != null) {
          final decoded = jsonDecode(rawRecent);
          if (decoded is List) recent.addAll(decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)));
        }
        lastUrl = savedUrl;
        lastName = savedName;
        await _loadLastChannel();
      } catch (e) {
        startupError = 'تعذر استعادة الاشتراك: $e';
      }
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _applyProfile(String value) async {
    try {
      final native = player.platform;
      if (native is NativePlayer) {
        if (value == 'low') {
          await native.setProperty('cache', 'no');
          await native.setProperty('demuxer-readahead-secs', '0');
        } else if (value == 'stable') {
          await native.setProperty('cache', 'yes');
          await native.setProperty('demuxer-readahead-secs', '4');
        } else {
          await native.setProperty('cache', 'yes');
          await native.setProperty('demuxer-readahead-secs', '1');
        }
      }
    } catch (_) {}
  }

  Future<void> _loadLastChannel() async {
    if (lastUrl != null && lastUrl!.isNotEmpty) {
      try {
        await player.open(Media(lastUrl!), play: true);
        await _applyProfile(playbackProfile);
      } catch (_) {}
    }
  }

  Future<void> _saveAccount(XtreamAccount value) async {
    final svc = XtreamService(value);
    await svc.verify();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('account', jsonEncode(value.toJson()));
    accounts.removeWhere((a) => a.host == value.host && a.username == value.username);
    accounts.add(value);
    await prefs.setString('accounts', jsonEncode(accounts.map((a) => a.toJson()).toList()));
    if (!mounted) return;
    setState(() {
      account = value;
      service = svc;
      tab = 0;
    });
    _snack('تم حفظ الاشتراك بنجاح');
  }

  Future<void> _activateAccount(XtreamAccount value) async {
    try {
      final next = XtreamService(value);
      await next.verify();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('account', jsonEncode(value.toJson()));
      await prefs.remove('last_url');
      await prefs.remove('last_name');
      await prefs.remove('recent_items');
      recent.clear();
      if (!mounted) return;
      setState(() { account = value; service = next; tab = 0; lastUrl = null; lastName = null; });
      await player.stop();
      _snack('تم التبديل إلى ${value.name}');
    } catch (e) { _snack('تعذر تفعيل الاشتراك: $e'); }
  }

  Future<void> playItem(String url, String name, {Map<String, dynamic>? item}) async {
    try {
      await player.open(Media(url), play: true);
      await _applyProfile(playbackProfile);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('last_url', url);
      await prefs.setString('last_name', name);
      if (item != null && item['stream_id'] != null) {
        recent.removeWhere((e) => '${e['stream_id']}' == '${item['stream_id']}');
        recent.insert(0, item);
        if (recent.length > 20) recent.removeLast();
        await prefs.setString('recent_items', jsonEncode(recent));
      }
      if (mounted) setState(() {
        lastUrl = url;
        lastName = name;
      });
    } catch (e) {
      _snack('تعذر تشغيل القناة: $e');
    }
  }

  Future<void> toggleFavourite(String id) async {
    setState(() => favourites.contains(id) ? favourites.remove(id) : favourites.add(id));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('favourites', favourites.toList());
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message), behavior: SnackBarBehavior.floating));
  }

  Future<void> _showLogin() async {
    await showDialog<void>(context: context, builder: (_) => AccountDialog(onSave: _saveAccount));
  }

  @override
  void dispose() {
    playerErrorSubscription?.cancel();
    playerPlayingSubscription?.cancel();
    player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (service == null) {
      return Scaffold(body: Center(child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.live_tv_rounded, color: cyan, size: 72),
          const SizedBox(height: 16), const Text('IPTV Player', style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8), const Text('أضف اشتراك Xtream Codes لبدء مشاهدة القنوات', textAlign: TextAlign.center, style: TextStyle(color: muted)),
          if (startupError != null) Padding(padding: const EdgeInsets.all(8), child: Text(startupError!, style: const TextStyle(color: Colors.orange))),
          const SizedBox(height: 20), FilledButton.icon(onPressed: _showLogin, icon: const Icon(Icons.add), label: const Text('إضافة اشتراك')),
        ])),
      )));
    }

    final pages = [
      LivePage(service: service!, player: player, controller: videoController, favourites: favourites, onPlay: playItem, onFavourite: toggleFavourite, gridMode: gridMode, onGridChanged: (v) async { setState(() => gridMode = v); final prefs = await SharedPreferences.getInstance(); await prefs.setBool('grid_mode', v); }, lastName: lastName),
      CatalogPage(title: 'الأفلام', load: service!.vodStreams, urlFor: service!.vodUrl, player: player, onPlay: playItem, favourites: favourites, onFavourite: toggleFavourite, type: CatalogType.movie),
      CatalogPage(title: 'المسلسلات', load: service!.series, urlFor: (_) => '', player: player, onPlay: playItem, favourites: favourites, onFavourite: toggleFavourite, type: CatalogType.series, seriesInfo: service!.seriesInfo, episodeUrl: service!.episodeUrl),
      FavoritesPage(key: ValueKey(favourites.length), service: service!, favourites: favourites, onPlay: playItem, onFavourite: toggleFavourite),
      RecentPage(items: recent, service: service!, onPlay: playItem),
      SettingsPage(account: account!, player: player, initialProfile: playbackProfile, onProfileChanged: (v) async {
        playbackProfile = v;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('play_profile', v);
        await _applyProfile(v);
      }, onAccount: _showLogin, onLogout: () async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('account'); await prefs.remove('accounts'); await prefs.remove('last_url'); await prefs.remove('last_name');
        accounts.clear();
        await player.stop();
        if (mounted) setState(() { account = null; service = null; });
      }),
    ];
    final labels = ['مباشر', 'أفلام', 'مسلسلات', 'المفضلة', 'السجل', 'الإعدادات'];
    final icons = [Icons.live_tv, Icons.movie, Icons.video_library, Icons.favorite, Icons.history, Icons.settings];
    return Scaffold(
      appBar: AppBar(
        title: Text(labels[tab], style: const TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          if (lastName != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Center(child: Text(lastName!, style: const TextStyle(color: muted, fontSize: 12), overflow: TextOverflow.ellipsis))),
          PopupMenuButton<XtreamAccount>(
            tooltip: 'تبديل الاشتراك',
            icon: const Icon(Icons.account_circle_outlined),
            onSelected: _activateAccount,
            itemBuilder: (_) => [
              ...accounts.map((a) => PopupMenuItem<XtreamAccount>(value: a, child: Row(children: [Icon(a.host == account!.host && a.username == account!.username ? Icons.check_circle : Icons.account_circle, color: cyan, size: 19), const SizedBox(width: 8), Expanded(child: Text(a.name, overflow: TextOverflow.ellipsis))]))),
            ],
          ),
          IconButton(tooltip: 'إضافة اشتراك', onPressed: _showLogin, icon: const Icon(Icons.add_circle_outline)),
        ],
      ),
      body: IndexedStack(index: tab, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (v) => setState(() => tab = v),
        destinations: List.generate(labels.length, (i) => NavigationDestination(icon: Icon(icons[i]), label: labels[i])),
      ),
    );
  }
}

class AccountDialog extends StatefulWidget {
  final Future<void> Function(XtreamAccount) onSave;
  const AccountDialog({super.key, required this.onSave});
  @override
  State<AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<AccountDialog> {
  final name = TextEditingController(text: 'اشتراكي');
  final host = TextEditingController();
  final user = TextEditingController();
  final pass = TextEditingController();
  bool busy = false;
  String? error;

  @override
  void dispose() { name.dispose(); host.dispose(); user.dispose(); pass.dispose(); super.dispose(); }

  Future<void> submit() async {
    if (host.text.trim().isEmpty || user.text.trim().isEmpty || pass.text.isEmpty) {
      setState(() => error = 'أكمل رابط السيرفر واسم المستخدم وكلمة المرور'); return;
    }
    setState(() { busy = true; error = null; });
    try {
      await widget.onSave(XtreamAccount(name: name.text.trim(), host: host.text.trim(), username: user.text.trim(), password: pass.text));
      if (mounted) Navigator.pop(context);
    } catch (e) { if (mounted) setState(() { error = e.toString().replaceFirst('Exception: ', ''); busy = false; }); }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        backgroundColor: panel,
        title: const Text('إضافة اشتراك Xtream'),
        content: SizedBox(width: 420, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'اسم الاشتراك')),
          const SizedBox(height: 10), TextField(controller: host, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Server URL', hintText: 'http://example.com:8080')),
          const SizedBox(height: 10), TextField(controller: user, decoration: const InputDecoration(labelText: 'Username')),
          const SizedBox(height: 10), TextField(controller: pass, obscureText: true, decoration: const InputDecoration(labelText: 'Password')),
          if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: const TextStyle(color: Colors.orange))),
        ]))),
        actions: [TextButton(onPressed: busy ? null : () => Navigator.pop(context), child: const Text('إلغاء')), FilledButton(onPressed: busy ? null : submit, child: busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('اتصال وحفظ'))],
      );
}

class LivePage extends StatefulWidget {
  final XtreamService service;
  final Player player;
  final VideoController controller;
  final Set<String> favourites;
  final Future<void> Function(String, String, {Map<String, dynamic>? item}) onPlay;
  final Future<void> Function(String) onFavourite;
  final bool gridMode;
  final ValueChanged<bool> onGridChanged;
  final String? lastName;
  const LivePage({super.key, required this.service, required this.player, required this.controller, required this.favourites, required this.onPlay, required this.onFavourite, required this.gridMode, required this.onGridChanged, this.lastName});
  @override
  State<LivePage> createState() => _LivePageState();
}

class _LivePageState extends State<LivePage> {
  List<Map<String, dynamic>> categories = [];
  List<Map<String, dynamic>> streams = [];
  String category = 'all';
  String search = '';
  bool busy = true;
  String? error;
  final searchController = TextEditingController();

  @override
  void initState() { super.initState(); _load(); }
  @override
  void didUpdateWidget(covariant LivePage oldWidget) { super.didUpdateWidget(oldWidget); if (oldWidget.service != widget.service) _load(); }
  @override
  void dispose() { searchController.dispose(); super.dispose(); }

  Future<void> _load() async {
    setState(() { busy = true; error = null; });
    try {
      final results = await Future.wait([widget.service.liveCategories(), widget.service.liveStreams()]);
      if (!mounted) return;
      setState(() { categories = results[0]; streams = results[1]; busy = false; });
    } catch (e) { if (mounted) setState(() { error = e.toString(); busy = false; }); }
  }

  List<Map<String, dynamic>> get filtered => streams.where((s) {
        final catOk = category == 'all' || '${s['category_id']}' == category;
        final q = search.toLowerCase();
        final name = '${s['name'] ?? ''}'.toLowerCase();
        final favOk = !showOnlyFav || widget.favourites.contains('${s['stream_id']}');
        return catOk && name.contains(q) && favOk;
      }).toList();
  bool showOnlyFav = false;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, constraints) {
        final wide = constraints.maxWidth > 760;
        final video = _videoPane();
        final list = _channelPane();
        if (wide) return Row(children: [Expanded(flex: 4, child: list), Expanded(flex: 6, child: video)]);
        return Column(children: [SizedBox(height: constraints.maxHeight * .34, child: video), Expanded(child: list)]);
      });

  Widget _videoPane() => Container(
        margin: const EdgeInsets.all(8),
        decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(18), border: Border.all(color: cyan.withOpacity(.35))),
        clipBehavior: Clip.antiAlias,
        child: Stack(children: [
          Positioned.fill(child: Video(controller: widget.controller)),
          Positioned(top: 10, right: 10, child: Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6), decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(20)), child: Text(widget.lastName ?? 'اختر قناة للمشاهدة', style: const TextStyle(fontSize: 12)))),
        ]),
      );

  Widget _channelPane() => Container(
        margin: const EdgeInsets.fromLTRB(4, 8, 8, 8),
        decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(18)),
        child: Column(children: [
          Padding(padding: const EdgeInsets.all(10), child: Row(children: [
            Expanded(child: TextField(controller: searchController, onChanged: (v) => setState(() => search = v), decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'ابحث عن قناة', isDense: true))),
            IconButton(tooltip: 'تحديث', onPressed: _load, icon: const Icon(Icons.refresh)),
            IconButton(tooltip: 'عرض المربعات / القائمة', onPressed: () => widget.onGridChanged(!widget.gridMode), icon: Icon(widget.gridMode ? Icons.view_list : Icons.grid_view)),
          ])),
          SizedBox(height: 42, child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
            _categoryChip('الكل', 'all'),
            ...categories.map((c) => _categoryChip('${c['category_name'] ?? ''}', '${c['category_id']}')),
          ])),
          Row(children: [
            const SizedBox(width: 12), const Text('القنوات', style: TextStyle(fontWeight: FontWeight.bold)),
            const Spacer(), TextButton.icon(onPressed: () => setState(() => showOnlyFav = !showOnlyFav), icon: Icon(showOnlyFav ? Icons.favorite : Icons.favorite_border, size: 17), label: Text(showOnlyFav ? 'كل القنوات' : 'المفضلة فقط')),
          ]),
          Expanded(child: busy ? const Center(child: CircularProgressIndicator()) : error != null ? _errorView(error!, _load) : filtered.isEmpty ? const Center(child: Text('لا توجد قنوات')) : widget.gridMode
              ? GridView.builder(padding: const EdgeInsets.all(8), gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 2, childAspectRatio: 2.6, crossAxisSpacing: 8, mainAxisSpacing: 8), itemCount: filtered.length, itemBuilder: (_, i) => _channelCard(filtered[i], true))
              : ListView.builder(itemCount: filtered.length, itemBuilder: (_, i) => _channelCard(filtered[i], false))),
        ]),
      );

  Widget _categoryChip(String label, String id) => Padding(padding: const EdgeInsets.symmetric(horizontal: 3), child: ChoiceChip(label: Text(label, overflow: TextOverflow.ellipsis), selected: category == id, onSelected: (_) => setState(() => category = id)));

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message), behavior: SnackBarBehavior.floating));
  }

  Future<void> _showEpg(Map<String, dynamic> item) async {
    try {
      final data = await widget.service.shortEpg('${item['stream_id']}');
      if (!mounted) return;
      showDialog<void>(context: context, builder: (_) => AlertDialog(
        backgroundColor: panel,
        title: Text('دليل البرامج - ${item['name'] ?? ''}'),
        content: SizedBox(width: 360, child: data.isEmpty
          ? const Text('لا تتوفر بيانات دليل البرامج لهذه القناة')
          : Column(mainAxisSize: MainAxisSize.min, children: data.map((e) => ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(_decodeHtml('${e['title'] ?? 'برنامج'}')),
              subtitle: Text('${e['start'] ?? ''}  -  ${e['end'] ?? ''}'),
            )).toList())),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('إغلاق'))],
      ));
    } catch (e) { _snack('تعذر تحميل دليل البرامج: $e'); }
  }

  Widget _channelCard(Map<String, dynamic> item, bool grid) {
    final id = '${item['stream_id']}';
    final name = '${item['name'] ?? 'قناة'}';
    final fav = widget.favourites.contains(id);
    final logo = item['stream_icon']?.toString() ?? '';
    return Card(color: Colors.white.withOpacity(.035), margin: const EdgeInsets.symmetric(horizontal: 7, vertical: 3), child: InkWell(
      borderRadius: BorderRadius.circular(12), onTap: () => widget.onPlay(widget.service.liveUrl(item), name, item: item),
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5), child: Row(children: [
        ClipRRect(borderRadius: BorderRadius.circular(8), child: logo.startsWith('http') ? Image.network(logo, width: 38, height: 38, fit: BoxFit.contain, errorBuilder: (_, __, ___) => _logoFallback()) : _logoFallback()),
        const SizedBox(width: 9), Expanded(child: Text(name, maxLines: grid ? 2 : 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
        IconButton(visualDensity: VisualDensity.compact, tooltip: 'دليل البرامج', onPressed: () => _showEpg(item), icon: const Icon(Icons.event_note, color: muted, size: 18)),
        IconButton(visualDensity: VisualDensity.compact, onPressed: () => widget.onFavourite(id), icon: Icon(fav ? Icons.favorite : Icons.favorite_border, color: fav ? Colors.pinkAccent : muted, size: 19)),
      ])),
    ));
  }

  Widget _logoFallback() => Container(width: 38, height: 38, color: navy, child: const Icon(Icons.live_tv, color: cyan, size: 21));
}

Widget _errorView(String error, VoidCallback retry) => Center(child: Padding(padding: const EdgeInsets.all(20), child: Column(mainAxisSize: MainAxisSize.min, children: [const Icon(Icons.wifi_off, size: 38, color: muted), const SizedBox(height: 10), Text(error, textAlign: TextAlign.center, style: const TextStyle(color: muted)), const SizedBox(height: 12), OutlinedButton.icon(onPressed: retry, icon: const Icon(Icons.refresh), label: const Text('إعادة المحاولة'))])));

enum CatalogType { movie, series }

class CatalogPage extends StatefulWidget {
  final String title;
  final Future<List<Map<String, dynamic>>> Function([String?]) load;
  final String Function(Map<String, dynamic>) urlFor;
  final Player player;
  final Future<void> Function(String, String, {Map<String, dynamic>? item}) onPlay;
  final Set<String> favourites;
  final Future<void> Function(String) onFavourite;
  final CatalogType type;
  final Future<Map<String, dynamic>> Function(String)? seriesInfo;
  final String Function(Map<String, dynamic>)? episodeUrl;
  const CatalogPage({super.key, required this.title, required this.load, required this.urlFor, required this.player, required this.onPlay, required this.favourites, required this.onFavourite, required this.type, this.seriesInfo, this.episodeUrl});
  @override
  State<CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends State<CatalogPage> {
  List<Map<String, dynamic>> items = [];
  bool busy = true;
  String? error;
  String query = '';
  final search = TextEditingController();
  @override
  void initState() { super.initState(); _load(); }
  @override
  void didUpdateWidget(covariant CatalogPage oldWidget) { super.didUpdateWidget(oldWidget); if (oldWidget.load != widget.load) _load(); }
  @override
  void dispose() { search.dispose(); super.dispose(); }
  Future<void> _load() async {
    setState(() { busy = true; error = null; });
    try { final data = await widget.load(); if (mounted) setState(() { items = data; busy = false; }); }
    catch (e) { if (mounted) setState(() { error = e.toString(); busy = false; }); }
  }
  @override
  Widget build(BuildContext context) {
    final shown = items.where((e) => '${e['name'] ?? e['title'] ?? ''}'.toLowerCase().contains(query.toLowerCase())).toList();
    if (busy) return const Center(child: CircularProgressIndicator());
    if (error != null) return _errorView(error!, _load);
    return Column(children: [Padding(padding: const EdgeInsets.all(12), child: TextField(controller: search, onChanged: (v) => setState(() => query = v), decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: 'ابحث في ${widget.title}', isDense: true))), Expanded(child: shown.isEmpty ? const Center(child: Text('لا توجد عناصر متاحة من الاشتراك')) : GridView.builder(padding: const EdgeInsets.all(12), gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 190, childAspectRatio: .68, crossAxisSpacing: 12, mainAxisSpacing: 12), itemCount: shown.length, itemBuilder: (_, i) => _tile(shown[i]))) ]);
  }
  Widget _tile(Map<String, dynamic> item) {
    final id = '${widget.type == CatalogType.movie ? item['stream_id'] : item['series_id']}';
    final name = '${item['name'] ?? 'بدون عنوان'}';
    final image = '${item['stream_icon'] ?? item['cover'] ?? ''}';
    return InkWell(onTap: () => widget.type == CatalogType.movie ? widget.onPlay(widget.urlFor(item), name, item: item) : _openSeries(item), child: Container(decoration: BoxDecoration(color: panel, borderRadius: BorderRadius.circular(14)), clipBehavior: Clip.antiAlias, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(child: image.startsWith('http') ? Image.network(image, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Center(child: Icon(Icons.movie, size: 42, color: muted))) : const Center(child: Icon(Icons.movie, size: 42, color: muted))),
      Padding(padding: const EdgeInsets.all(8), child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600))),
    ])));
  }
  Future<void> _openSeries(Map<String, dynamic> item) async {
    final info = await widget.seriesInfo!('${item['series_id']}');
    final episodes = <Map<String, dynamic>>[];
    final raw = info['episodes'];
    if (raw is Map) for (final season in raw.values) { if (season is List) episodes.addAll(season.whereType<Map>().map((e) => Map<String, dynamic>.from(e))); }
    if (!mounted) return;
    showModalBottomSheet(context: context, backgroundColor: panel, isScrollControlled: true, builder: (_) => SafeArea(child: SizedBox(height: MediaQuery.sizeOf(context).height * .7, child: Column(children: [Padding(padding: const EdgeInsets.all(16), child: Text('${item['name']}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))), Expanded(child: episodes.isEmpty ? const Center(child: Text('لا توجد حلقات متاحة')) : ListView.builder(itemCount: episodes.length, itemBuilder: (_, i) { final ep = episodes[i]; final name = '${ep['title'] ?? ep['name'] ?? 'الحلقة ${i + 1}'}'; return ListTile(leading: const Icon(Icons.play_circle_outline, color: cyan), title: Text(name), onTap: () { Navigator.pop(context); widget.onPlay(widget.episodeUrl!(ep), name, item: ep); }); }))]))));
  }
}

class FavoritesPage extends StatefulWidget {
  final XtreamService service;
  final Set<String> favourites;
  final Future<void> Function(String, String, {Map<String, dynamic>? item}) onPlay;
  final Future<void> Function(String) onFavourite;
  const FavoritesPage({super.key, required this.service, required this.favourites, required this.onPlay, required this.onFavourite});
  @override
  State<FavoritesPage> createState() => _FavoritesPageState();
}
class _FavoritesPageState extends State<FavoritesPage> {
  List<Map<String, dynamic>> items = [];
  bool busy = true;
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async { try { final all = await widget.service.liveStreams(); if (mounted) setState(() { items = all.where((e) => widget.favourites.contains('${e['stream_id']}')).toList(); busy = false; }); } catch (_) { if (mounted) setState(() => busy = false); } }
  @override
  Widget build(BuildContext context) => busy ? const Center(child: CircularProgressIndicator()) : items.isEmpty ? const Center(child: Text('لم تضف قنوات للمفضلة بعد')) : ListView.builder(itemCount: items.length, itemBuilder: (_, i) { final item = items[i]; final name = '${item['name'] ?? 'قناة'}'; return ListTile(leading: const Icon(Icons.live_tv, color: cyan), title: Text(name), trailing: IconButton(icon: const Icon(Icons.favorite, color: Colors.pinkAccent), onPressed: () async { await widget.onFavourite('${item['stream_id']}'); setState(() => items.removeAt(i)); }), onTap: () => widget.onPlay(widget.service.liveUrl(item), name, item: item)); });
}

class RecentPage extends StatelessWidget {
  final List<Map<String, dynamic>> items;
  final XtreamService service;
  final Future<void> Function(String, String, {Map<String, dynamic>? item}) onPlay;
  const RecentPage({super.key, required this.items, required this.service, required this.onPlay});
  @override
  Widget build(BuildContext context) => items.isEmpty
      ? const Center(child: Text('لا يوجد سجل مشاهدة بعد'))
      : ListView.builder(itemCount: items.length, itemBuilder: (_, i) {
          final item = items[i];
          final name = '${item['name'] ?? 'قناة'}';
          return ListTile(leading: const Icon(Icons.history, color: cyan), title: Text(name), onTap: () => onPlay(service.liveUrl(item), name, item: item));
        });
}

String _decodeHtml(String value) => value
    .replaceAll('&amp;', '&')
    .replaceAll('&#039;', "'")
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>');

class SettingsPage extends StatefulWidget {
  final XtreamAccount account;
  final Player player;
  final VoidCallback onAccount;
  final VoidCallback onLogout;
  final String initialProfile;
  final ValueChanged<String> onProfileChanged;
  const SettingsPage({super.key, required this.account, required this.player, required this.initialProfile, required this.onProfileChanged, required this.onAccount, required this.onLogout});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}
class _SettingsPageState extends State<SettingsPage> {
  late String profile;
  @override
  void initState() { super.initState(); profile = widget.initialProfile; }
  void changeProfile(String value) { setState(() => profile = value); widget.onProfileChanged(value); }
  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(16), children: [
    Card(color: panel, child: ListTile(leading: const Icon(Icons.account_circle, color: cyan), title: Text(widget.account.name), subtitle: Text(widget.account.host, maxLines: 1, overflow: TextOverflow.ellipsis), trailing: IconButton(onPressed: widget.onAccount, icon: const Icon(Icons.edit)))),
    const SizedBox(height: 14), const Text('محرك التشغيل', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
    Card(color: panel, child: Column(children: [
      RadioListTile<String>(value: 'low', groupValue: profile, onChanged: (v) => changeProfile(v!), title: const Text('Ultra Low Latency'), subtitle: const Text('Buffer منخفض لبدء أسرع - قد يزيد التقطيع')), 
      RadioListTile<String>(value: 'balanced', groupValue: profile, onChanged: (v) => changeProfile(v!), title: const Text('Balanced'), subtitle: const Text('توازن بين السرعة والثبات')),
      RadioListTile<String>(value: 'stable', groupValue: profile, onChanged: (v) => changeProfile(v!), title: const Text('Maximum Stability'), subtitle: const Text('سماحية Buffer أكبر عند ضعف الاتصال')),
    ])),
    const SizedBox(height: 12), Card(color: panel, child: ListTile(leading: const Icon(Icons.info_outline, color: cyan), title: const Text('معلومات التطبيق'), subtitle: const Text('IPTV Player • Xtream Codes • MPEG-TS / HLS'))),
    Card(color: panel, child: ListTile(leading: const Icon(Icons.logout, color: Colors.orange), title: const Text('تسجيل الخروج من الاشتراك'), onTap: widget.onLogout)),
    const Padding(padding: EdgeInsets.all(12), child: Text('تنبيه: تقليل التأخير يعتمد أيضاً على إعدادات البث والسيرفر والإنترنت. لا يمكن ضمان تأخير صفري.', style: TextStyle(color: muted, fontSize: 12))),
  ]);
}
