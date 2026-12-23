import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../i18n.dart';
import 'live_recordings.dart';
import 'live_tv_screen.dart'
    show LiveLogo, LiveProgramImage, liveHm, liveLeft, playLiveChannel, toggleLiveFavorite;

/// GUIDE TV de la TV en direct, pensé pour la télécommande :
///  • en haut, la fiche de l'émission sélectionnée (image, titre, horaire, résumé) ;
///  • une barre de filtres : Quand (maintenant, ce soir, demain…), Langue, Pays,
///    Mes chaînes, Chercher, Aller à (début / fin / numéro) ;
///  • la grille : lignes compactes numérotées, défilement libre sur ~3 jours.
/// Télécommande : flèches = se déplacer, OK = regarder (en cours) ou fiche, OK maintenu /
/// Menu = Mes chaînes, CH+/CH− = page, chiffres = n° de chaîne.
/// Téléphone / tablette : toucher une émission = fiche, glisser = avancer dans le temps.
class LiveTvGuideScreen extends StatefulWidget {
  const LiveTvGuideScreen({
    super.key,
    required this.channels,
    required this.favorites,
    this.initialCountry,
    this.initialMine = false,
  });

  /// Toutes les chaînes qui ont un guide (ordre du serveur).
  final List<Map<String, dynamic>> channels;
  final Set<String> favorites;
  final String? initialCountry;
  final bool initialMine;

  @override
  State<LiveTvGuideScreen> createState() => _LiveTvGuideScreenState();
}

const _langNames = <String, String>{
  'fra': 'Français',
  'eng': 'English',
  'spa': 'Español',
  'deu': 'Deutsch',
  'ita': 'Italiano',
  'nld': 'Nederlands',
  'por': 'Português',
};
const _langNamesEn = <String, String>{
  'fra': 'French',
  'eng': 'English',
  'spa': 'Spanish',
  'deu': 'German',
  'ita': 'Italian',
  'nld': 'Dutch',
  'por': 'Portuguese',
};
String _langName(String l) => (CvLang.isEn ? _langNamesEn[l] : _langNames[l]) ?? l;
const _countryOrder = ['Canada', 'France', 'USA', 'Belgique', 'Suisse', 'Luxembourg', 'Royaume-Uni'];
const _allLang = '*', _otherLang = '?', _allCountries = '*';
const _days = ['lundi', 'mardi', 'mercredi', 'jeudi', 'vendredi', 'samedi', 'dimanche'];

int _n(Object? v) => (v as num?)?.toInt() ?? 0;

String _fold(String s) {
  const from = 'àâäáãåçéèêëíìîïñóòôöõúùûüÿ';
  const to = 'aaaaaaceeeeiiiinooooouuuuy';
  final b = StringBuffer();
  for (final r in s.toLowerCase().runes) {
    final c = String.fromCharCode(r);
    final i = from.indexOf(c);
    b.write(i >= 0 ? to[i] : c);
  }
  return b.toString();
}

/// « Aujourd’hui », « Demain », « Samedi 14 ».
String _dayLabel(num t) {
  final d = DateTime.fromMillisecondsSinceEpoch(t.toInt() * 1000);
  final now = DateTime.now();
  final diff = DateTime(d.year, d.month, d.day).difference(DateTime(now.year, now.month, now.day)).inDays;
  if (diff == 0) return tr('Aujourd’hui');
  if (diff == 1) return tr('Demain');
  if (diff == -1) return tr('Hier');
  if (CvLang.isEn) return '${cvWeekdayName(d.weekday)} ${d.day}';
  final w = _days[d.weekday - 1];
  return '${w[0].toUpperCase()}${w.substring(1)} ${d.day}';
}

int _at(int dayOffset, int hour) {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day + dayOffset, hour).millisecondsSinceEpoch ~/ 1000;
}

class _LiveTvGuideScreenState extends State<LiveTvGuideScreen> {
  static const _chunk = 6 * 3600;

  // ── dimensions ─────────────────────────────────────────────────────────────
  double _rowH(CvFormat f) => f.isTv ? 50 : (f.isPhone ? 60 : 56);
  double _chanW(CvFormat f) => f.isTv ? 214 : (f.isPhone ? 112 : 200);
  double _hourW(CvFormat f) => f.isTv ? 290 : (f.isPhone ? 220 : 280);
  double _pps(CvFormat f) => _hourW(f) / 3600;
  static const double _rulerH = 32;

  // ── état ───────────────────────────────────────────────────────────────────
  final ScrollController _vc = ScrollController();
  final FocusNode _gridFocus = FocusNode(debugLabel: 'live-guide-grid');
  final FocusNode _barFocus = FocusNode(debugLabel: 'live-guide-bar');
  final ValueNotifier<double> _view = ValueNotifier<double>(0); // début de la fenêtre (s)
  final ValueNotifier<int> _rev = ValueNotifier<int>(0); // données / sélection
  final ValueNotifier<int> _nowN = ValueNotifier<int>(DateTime.now().millisecondsSinceEpoch ~/ 1000);
  late final Set<String> _favs = {...widget.favorites};
  final Map<String, List<Map<String, dynamic>>> _progs = {};
  final Set<String> _have = {}; // « id|tranche » déjà demandés
  late final int _base; // début des données (≈ maintenant − 1 h)
  int get _maxT => _base + 3600 + 72 * 3600;

  String _lang = 'fra';
  String _country = _allCountries;
  bool _mine = false;
  String _query = '';
  List<Map<String, dynamic>> _rows = [];

  int _selRow = 0;
  double _selT = 0;
  double _trackW = 600;
  bool _fetching = false, _again = false;
  Timer? _tick, _debounce, _digitsTimer;
  String _digits = '';
  DateTime? _okDown;

  Api get _api => context.read<AppState>().api!;
  final LiveRecordings _recs = LiveRecordings.instance;
  void _recsChanged() => _rev.value++;

  @override
  void initState() {
    super.initState();
    final now = _nowN.value;
    _base = (now - 3600) ~/ 1800 * 1800;
    _selT = now.toDouble();
    _view.value = ((now - 1800) ~/ 1800 * 1800).toDouble();
    // ce que l'annuaire connaît déjà (en cours / ensuite) s'affiche tout de suite
    for (final c in widget.channels) {
      final id = '${c['id']}';
      for (final k in const ['current_program', 'next_program']) {
        final p = c[k];
        if (p is Map && p['title'] != null) _merge(id, [Map<String, dynamic>.from(p)]);
      }
    }
    if (widget.initialMine) _mine = true;
    if (widget.initialCountry != null) _country = widget.initialCountry!;
    _applyFilters();
    _restorePrefs();
    _vc.addListener(_scheduleLoad);
    _view.addListener(_scheduleLoad);
    _tick = Timer.periodic(const Duration(seconds: 30),
        (_) => _nowN.value = DateTime.now().millisecondsSinceEpoch ~/ 1000);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (CvTokens.of(context).format.isTv) _gridFocus.requestFocus();
      _load();
      _recs.load(_api);
    });
    _recs.addListener(_recsChanged);
  }

  @override
  void dispose() {
    _recs.removeListener(_recsChanged);
    _tick?.cancel();
    _debounce?.cancel();
    _digitsTimer?.cancel();
    _vc.dispose();
    _gridFocus.dispose();
    _barFocus.dispose();
    _view.dispose();
    _rev.dispose();
    _nowN.dispose();
    super.dispose();
  }

  // ── filtres ────────────────────────────────────────────────────────────────
  Future<void> _restorePrefs() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    final lang = p.getString('live_guide_lang');
    final country = p.getString('live_guide_country');
    setState(() {
      if (lang != null) _lang = lang;
      if (country != null && widget.initialCountry == null && !widget.initialMine) _country = country;
      _applyFilters();
    });
    _load();
  }

  void _savePrefs() {
    SharedPreferences.getInstance().then((p) {
      p.setString('live_guide_lang', _lang);
      p.setString('live_guide_country', _country);
    });
  }

  /// Langues proposées : français, anglais, puis celles qui ont au moins 5 chaînes.
  late final List<String> _mainLangs = () {
    final count = <String, int>{};
    for (final c in widget.channels) {
      final l = '${c['language'] ?? ''}';
      count[l] = (count[l] ?? 0) + 1;
    }
    final out = <String>['fra', 'eng'];
    for (final l in _langNames.keys) {
      if (!out.contains(l) && (count[l] ?? 0) >= 5) out.add(l);
    }
    return out;
  }();

  bool _langOk(Map c, String lang) {
    if (lang == _allLang) return true;
    final l = '${c['language'] ?? ''}';
    if (lang == _otherLang) return !_mainLangs.contains(l);
    return l == lang;
  }

  late final List<String> _countries = () {
    final seen = <String>{for (final c in widget.channels) '${c['country'] ?? c['group'] ?? ''}'}..remove('');
    return [
      ..._countryOrder.where(seen.contains),
      ...(seen.difference(_countryOrder.toSet()).toList()..sort()),
    ];
  }();

  void _applyFilters() {
    final q = _fold(_query.trim());
    final list = [
      for (final c in widget.channels)
        if (_langOk(c, _lang) &&
            (_country == _allCountries || '${c['country'] ?? c['group']}' == _country) &&
            (!_mine || _favs.contains('${c['id']}')) &&
            (q.isEmpty || _fold('${c['name']}').contains(q)))
          c
    ];
    // Mes chaînes d'abord, puis l'ordre du serveur (chaînes connues, pays, nom)
    _rows = [...list.where((c) => _favs.contains('${c['id']}')), ...list.where((c) => !_favs.contains('${c['id']}'))];
    _selRow = _rows.isEmpty ? 0 : _selRow.clamp(0, _rows.length - 1);
  }

  void _refilter(VoidCallback change) {
    setState(() {
      change();
      _selRow = 0;
      _applyFilters();
    });
    if (_vc.hasClients) _vc.jumpTo(0);
    _savePrefs();
    _rev.value++;
    _load();
  }

  // ── données ────────────────────────────────────────────────────────────────
  void _merge(String id, List<Map<String, dynamic>> l) {
    final m = <int, Map<String, dynamic>>{for (final p in _progs[id] ?? const []) _n(p['start']): p};
    for (final p in l) {
      if (_n(p['end']) > _n(p['start'])) m[_n(p['start'])] = p;
    }
    _progs[id] = m.values.toList()..sort((a, b) => _n(a['start']).compareTo(_n(b['start'])));
  }

  int _chunkOf(num t) => ((t - _base) ~/ _chunk).clamp(0, (_maxT - _base) ~/ _chunk);

  void _scheduleLoad() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 220), _load);
  }

  /// Charge, par tranches de 6 h, les émissions des lignes visibles (+ marge).
  Future<void> _load() async {
    if (_fetching) {
      _again = true;
      return;
    }
    _fetching = true;
    try {
      do {
        _again = false;
        if (_rows.isEmpty || !mounted) break;
        final f = CvTokens.of(context).format;
        final rowH = _rowH(f);
        final first = _vc.hasClients ? (_vc.offset / rowH).floor() : _selRow;
        final visible = _vc.hasClients ? (_vc.position.viewportDimension / rowH).ceil() : 12;
        final lo = math.max(0, math.min(first, _selRow) - 4);
        final hi = math.min(_rows.length, math.max(first + visible, _selRow + 1) + 14);
        final rows = _rows.sublist(lo, math.max(lo, hi));
        final span = _trackW / _pps(f);
        final c0 = _chunkOf(math.max(_base.toDouble(), math.min(_view.value, _selT) - 1800));
        final c1 = _chunkOf(math.min(_maxT - 1.0, math.max(_view.value + span, _selT) + 2 * 3600));
        for (var c = c0; c <= c1; c++) {
          final ids = [for (final ch in rows) if (!_have.contains('${ch['id']}|$c')) '${ch['id']}'];
          if (ids.isEmpty) continue;
          for (final id in ids) {
            _have.add('$id|$c');
          }
          final res = await _api.liveTvGuide(ids, start: _base + c * _chunk, hours: 6);
          if (!mounted) return;
          res.forEach(_merge);
          _rev.value++;
        }
      } while (_again && mounted);
    } finally {
      _fetching = false;
    }
  }

  void _reloadAll() {
    _have.clear();
    _load();
    _recs.load(_api);
  }

  // ── sélection / déplacements ───────────────────────────────────────────────
  List<Map<String, dynamic>> _list(int row) =>
      row < 0 || row >= _rows.length ? const [] : (_progs['${_rows[row]['id']}'] ?? const []);

  Map<String, dynamic>? _progAt(int row, num t) {
    for (final p in _list(row)) {
      if (_n(p['start']) <= t && t < _n(p['end'])) return p;
    }
    return null;
  }

  Map<String, dynamic>? get _selProg => _progAt(_selRow, _selT);

  double _floorHalf(num t) => (t ~/ 1800 * 1800).toDouble();

  void _showTime(num s) {
    final f = CvTokens.of(context).format;
    final span = _trackW / _pps(f);
    var v = _view.value;
    if (s < v) {
      v = _floorHalf(s);
    } else if (s >= v + span * .78) {
      v = _floorHalf(s) - 1800;
    }
    v = v.clamp(_base.toDouble(), math.max(_base.toDouble(), _maxT - span));
    if (v != _view.value) _view.value = v;
  }

  void _showRow(int row) {
    if (!_vc.hasClients) return;
    final rowH = _rowH(CvTokens.of(context).format);
    final top = row * rowH, vp = _vc.position.viewportDimension;
    double? to;
    if (top < _vc.offset) {
      to = top;
    } else if (top + rowH > _vc.offset + vp) {
      to = top + rowH - vp;
    }
    if (to != null) _vc.jumpTo(to.clamp(0.0, _vc.position.maxScrollExtent));
  }

  void _select(int row, num t) {
    if (_rows.isEmpty) return;
    _selRow = row.clamp(0, _rows.length - 1);
    _selT = t.clamp(_base, _maxT - 1).toDouble();
    _showRow(_selRow);
    _rev.value++;
  }

  void _moveH(int dir) {
    final l = _list(_selRow);
    final cur = _selProg;
    num t;
    if (dir > 0) {
      final from = cur != null ? _n(cur['end']) : _selT + 1;
      final nx = l.where((p) => _n(p['start']) >= from).firstOrNull;
      t = nx != null ? _n(nx['start']) : (cur != null ? _n(cur['end']) : _selT + 1800);
    } else {
      final before = cur != null ? math.max(_n(cur['start']), _view.value) : _selT;
      final pv = l.where((p) => _n(p['start']) < before && _n(p['end']) <= before + 1).lastOrNull;
      t = pv != null ? math.max(_n(pv['start']), _base) : before - 1800;
    }
    if (t < _base || t >= _maxT) return;
    _select(_selRow, t);
    _showTime(t);
  }

  void _moveV(int delta) {
    if (_rows.isEmpty) return;
    final to = (_selRow + delta).clamp(0, _rows.length - 1);
    // garde l'heure : l'émission de la nouvelle ligne qui couvre le curseur
    _select(to, math.max(_selT, _view.value));
  }

  void _goNow() {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _select(_selRow, now);
    _view.value = math.max(_base.toDouble(), _floorHalf(now - 1800));
  }

  void _goTo(int t) {
    _select(_selRow, t);
    _view.value = (_floorHalf(t) - 1800).clamp(_base.toDouble(), _maxT.toDouble());
  }

  int get _pageRows {
    if (!_vc.hasClients) return 6;
    return math.max(1, (_vc.position.viewportDimension / _rowH(CvTokens.of(context).format)).floor() - 1);
  }

  // ── actions ────────────────────────────────────────────────────────────────
  void _activate() {
    if (_rows.isEmpty) return;
    final c = _rows[_selRow];
    final p = _selProg;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (p == null || (_n(p['start']) <= now && now < _n(p['end']))) {
      playLiveChannel(context, _api, c);
    } else {
      _showProgram(c, p);
    }
  }

  Future<void> _toggleFav(Map<String, dynamic> c) async {
    final on = await toggleLiveFavorite(context, _api, c, _favs.contains('${c['id']}'));
    if (on == null || !mounted) return;
    setState(() {
      on ? _favs.add('${c['id']}') : _favs.remove('${c['id']}');
      if (_mine) _applyFilters();
    });
    _rev.value++;
  }

  void _typeDigit(int d) {
    _digits = '$_digits$d';
    if (_digits.length > 4) _digits = _digits.substring(_digits.length - 4);
    _digitsTimer?.cancel();
    _rev.value++;
    _digitsTimer = Timer(const Duration(milliseconds: 1100), () {
      final n = int.tryParse(_digits) ?? 0;
      _digits = '';
      if (n >= 1 && _rows.isNotEmpty) _select(math.min(n, _rows.length) - 1, math.max(_selT, _view.value));
      _rev.value++;
    });
  }

  KeyEventResult _onGridKey(FocusNode node, KeyEvent e) {
    final k = e.logicalKey;
    final isOk = k == LogicalKeyboardKey.select ||
        k == LogicalKeyboardKey.enter ||
        k == LogicalKeyboardKey.numpadEnter ||
        k == LogicalKeyboardKey.gameButtonA;
    if (isOk) {
      if (e is KeyDownEvent) {
        _okDown = DateTime.now();
      } else if (e is KeyUpEvent && _okDown != null) {
        final held = DateTime.now().difference(_okDown!);
        _okDown = null;
        if (held >= const Duration(milliseconds: 550)) {
          if (_rows.isNotEmpty) _toggleFav(_rows[_selRow]);
        } else {
          _activate();
        }
      }
      return KeyEventResult.handled;
    }
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (k == LogicalKeyboardKey.arrowRight) {
      _moveH(1);
    } else if (k == LogicalKeyboardKey.arrowLeft) {
      _moveH(-1);
    } else if (k == LogicalKeyboardKey.arrowDown) {
      _moveV(1);
    } else if (k == LogicalKeyboardKey.arrowUp) {
      if (_selRow == 0) {
        _barFocus.requestFocus();
      } else {
        _moveV(-1);
      }
    } else if (k == LogicalKeyboardKey.channelDown || k == LogicalKeyboardKey.pageDown) {
      _moveV(_pageRows);
    } else if (k == LogicalKeyboardKey.channelUp || k == LogicalKeyboardKey.pageUp) {
      _moveV(-_pageRows);
    } else if (k == LogicalKeyboardKey.home) {
      _select(0, _selT);
    } else if (k == LogicalKeyboardKey.end) {
      _select(_rows.length - 1, _selT);
    } else if (k == LogicalKeyboardKey.contextMenu) {
      if (e is KeyDownEvent && _rows.isNotEmpty) _toggleFav(_rows[_selRow]);
    } else if (k == LogicalKeyboardKey.info || k == LogicalKeyboardKey.mediaRecord) {
      final p = _selProg;
      if (e is KeyDownEvent && _rows.isNotEmpty && p != null) _showProgram(_rows[_selRow], p);
    } else {
      final d = _digitOf(k);
      if (d == null) return KeyEventResult.ignored;
      if (e is KeyDownEvent) _typeDigit(d);
    }
    return KeyEventResult.handled;
  }

  static final _digitKeys = <LogicalKeyboardKey, int>{
    LogicalKeyboardKey.digit0: 0, LogicalKeyboardKey.digit1: 1, LogicalKeyboardKey.digit2: 2,
    LogicalKeyboardKey.digit3: 3, LogicalKeyboardKey.digit4: 4, LogicalKeyboardKey.digit5: 5,
    LogicalKeyboardKey.digit6: 6, LogicalKeyboardKey.digit7: 7, LogicalKeyboardKey.digit8: 8,
    LogicalKeyboardKey.digit9: 9,
    LogicalKeyboardKey.numpad0: 0, LogicalKeyboardKey.numpad1: 1, LogicalKeyboardKey.numpad2: 2,
    LogicalKeyboardKey.numpad3: 3, LogicalKeyboardKey.numpad4: 4, LogicalKeyboardKey.numpad5: 5,
    LogicalKeyboardKey.numpad6: 6, LogicalKeyboardKey.numpad7: 7, LogicalKeyboardKey.numpad8: 8,
    LogicalKeyboardKey.numpad9: 9,
  };
  static int? _digitOf(LogicalKeyboardKey k) => _digitKeys[k];

  // ── menus de la barre ──────────────────────────────────────────────────────
  Future<void> _pickWhen(BuildContext ctx) async {
    final now = DateTime.now();
    final items = <CvMenuItem<int>>[
      CvMenuItem(0, tr('Maintenant'), icon: Icons.my_location_rounded),
      if (now.hour < 22) CvMenuItem(_at(0, 20), tr('Ce soir'), icon: Icons.nights_stay_rounded, trailing: tr('20 h')),
      CvMenuItem(_at(1, 8), tr('Demain matin'), icon: Icons.wb_sunny_rounded, trailing: tr('8 h')),
      CvMenuItem(_at(1, 20), tr('Demain soir'), icon: Icons.nights_stay_rounded, trailing: tr('20 h')),
      CvMenuItem(_at(2, 20), tr('{day} soir', {'day': _dayLabel(_at(2, 20)).split(' ').first}),
          icon: Icons.event_rounded, trailing: tr('20 h')),
    ];
    final pick = await CvMenu.show<int>(ctx, title: tr('Quand ?'), hasSelection: false, items: items);
    if (pick == null || !mounted) return;
    pick.value == 0 ? _goNow() : _goTo(pick.value);
    _gridFocus.requestFocus();
  }

  Future<void> _pickLang(BuildContext ctx) async {
    final count = <String, int>{};
    for (final c in widget.channels) {
      for (final l in [_allLang, ..._mainLangs, _otherLang]) {
        if (_langOk(c, l)) count[l] = (count[l] ?? 0) + 1;
      }
    }
    final pick = await CvMenu.show<String>(ctx, title: tr('Langue des chaînes'), selected: _lang, items: [
      CvMenuItem(_allLang, tr('Toutes les langues'), icon: Icons.public_rounded, trailing: '${count[_allLang] ?? 0}'),
      for (final l in _mainLangs)
        CvMenuItem(l, _langName(l), icon: Icons.translate_rounded, trailing: '${count[l] ?? 0}'),
      if ((count[_otherLang] ?? 0) > 0)
        CvMenuItem(_otherLang, tr('Autres langues'), icon: Icons.translate_rounded, trailing: '${count[_otherLang]}'),
    ]);
    if (pick == null || !mounted) return;
    _refilter(() => _lang = pick.value);
  }

  Future<void> _pickCountry(BuildContext ctx) async {
    final count = <String, int>{};
    for (final c in widget.channels) {
      if (!_langOk(c, _lang)) continue;
      final k = '${c['country'] ?? c['group']}';
      count[k] = (count[k] ?? 0) + 1;
    }
    final total = count.values.fold<int>(0, (a, b) => a + b);
    final pick = await CvMenu.show<String>(ctx, title: tr('Pays'), selected: _country, items: [
      CvMenuItem(_allCountries, tr('Tous les pays'), icon: Icons.public_rounded, trailing: '$total'),
      for (final k in _countries)
        if ((count[k] ?? 0) > 0) CvMenuItem(k, trIf(k), icon: Icons.place_rounded, trailing: '${count[k]}'),
    ]);
    if (pick == null || !mounted) return;
    _refilter(() => _country = pick.value);
  }

  Future<void> _search() async {
    final ctl = TextEditingController(text: _query);
    final q = await CvSheet.show<String>(
      context,
      title: tr('Chercher une chaîne'),
      builder: (ctx) {
        final f = CvTokens.of(ctx).format;
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            controller: ctl,
            autofocus: true,
            textInputAction: TextInputAction.search,
            style: CvType.title(f),
            decoration: InputDecoration(
                hintText: tr('Nom de la chaîne (TVA, TF1, CNN…)'), prefixIcon: const Icon(Icons.search_rounded)),
            onSubmitted: (v) => Navigator.of(ctx).pop(v),
          ),
          const SizedBox(height: CvSpace.s4),
          CvButton.accent(
              label: tr('Chercher'),
              icon: Icons.search_rounded,
              expand: true,
              onPressed: () => Navigator.of(ctx).pop(ctl.text)),
          if (_query.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s2),
            CvButton.secondary(
                label: tr('Effacer la recherche'),
                icon: Icons.close_rounded,
                expand: true,
                onPressed: () => Navigator.of(ctx).pop('')),
          ],
        ]);
      },
    );
    ctl.dispose();
    if (q == null || !mounted) return;
    _refilter(() => _query = q.trim());
    _gridFocus.requestFocus();
  }

  Future<void> _pickJump(BuildContext ctx) async {
    if (_rows.isEmpty) return;
    final pick = await CvMenu.show<String>(ctx, title: tr('Aller à'), hasSelection: false, items: [
      CvMenuItem('first', tr('Première chaîne'), icon: Icons.vertical_align_top_rounded, trailing: '1'),
      CvMenuItem('last', tr('Dernière chaîne'), icon: Icons.vertical_align_bottom_rounded, trailing: '${_rows.length}'),
      CvMenuItem('num', tr('Chaîne numéro…'), icon: Icons.dialpad_rounded),
    ]);
    if (pick == null || !mounted) return;
    if (pick.value == 'first') _select(0, _selT);
    if (pick.value == 'last') _select(_rows.length - 1, _selT);
    if (pick.value == 'num') {
      final ctl = TextEditingController();
      final v = await CvSheet.show<String>(
        context,
        title: tr('Numéro de la chaîne (1 à {n})', {'n': _rows.length}),
        builder: (c) => TextField(
          controller: ctl,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onSubmitted: (v) => Navigator.of(c).pop(v),
        ),
      );
      ctl.dispose();
      final n = int.tryParse(v ?? '') ?? 0;
      if (n >= 1 && mounted) _select(math.min(n, _rows.length) - 1, _selT);
    }
    _gridFocus.requestFocus();
  }

  // ── construction ───────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final tv = f.isTv;
    final pad = tv ? CvSpace.tvSafe.left : CvSpace.gutter(f);
    final body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (!f.isPhone)
        Padding(
          padding: EdgeInsets.fromLTRB(pad, tv ? CvSpace.tvSafe.top : CvSpace.s3, pad, CvSpace.s3),
          child: ValueListenableBuilder<int>(valueListenable: _rev, builder: (_, __, ___) => _hero(f)),
        ),
      Padding(
        padding: EdgeInsets.fromLTRB(pad, f.isPhone ? CvSpace.s2 : 0, pad, CvSpace.s3),
        child: _bar(f),
      ),
      Expanded(
        child: Padding(
          padding: EdgeInsets.only(left: tv ? pad : 0, right: tv ? pad : 0, bottom: tv ? CvSpace.s4 : 0),
          child: _rows.isEmpty ? _empty() : _grid(f),
        ),
      ),
    ]);
    return Scaffold(
      backgroundColor: CvColors.bg,
      appBar: f.isPhone
          ? AppBar(titleSpacing: 0, title: Text(tr('Guide TV')), actions: [
              IconButton(tooltip: tr('Actualiser'), icon: const Icon(Icons.refresh_rounded), onPressed: _reloadAll),
            ])
          : null,
      body: SafeArea(top: f.isPhone, bottom: false, child: body),
    );
  }

  Widget _empty() => CvEmpty(
        icon: Icons.live_tv_rounded,
        title: tr('Aucune chaîne'),
        message: _query.isNotEmpty
            ? tr('Aucune chaîne ne correspond à « {q} » avec ces filtres.', {'q': _query})
            : (_mine
                ? tr('Aucune de tes chaînes ne correspond à ces filtres.')
                : tr('Aucune chaîne avec un guide pour ces filtres.')),
        actionLabel: tr('Tout afficher'),
        onAction: () => _refilter(() {
          _lang = _allLang;
          _country = _allCountries;
          _mine = false;
          _query = '';
        }),
      );

  // Fiche de l'émission sélectionnée (tablette / TV).
  Widget _hero(CvFormat f) {
    final h = f.isTv ? 132.0 : 140.0;
    if (_rows.isEmpty) return SizedBox(height: h);
    final c = _rows[_selRow];
    final p = _selProg;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final img = '${p?['image'] ?? ''}';
    final live = p != null && _n(p['start']) <= now && now < _n(p['end']);
    final when = p == null
        ? ''
        : '${live ? (CvLang.isEn ? 'On now' : 'En cours') : _dayLabel(_n(p['start']))} · ${liveHm(_n(p['start']))} – ${liveHm(_n(p['end']))}'
            '${live ? ' · ${liveLeft(_n(p['end']))}' : ''}';
    final desc = '${p?['description'] ?? ''}';
    return SizedBox(
      height: h,
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRRect(
            borderRadius: CvRadius.brMd,
            child: Stack(fit: StackFit.expand, children: [
              Container(
                color: CvColors.surface2,
                alignment: Alignment.center,
                child: LiveLogo('${c['logo'] ?? ''}', width: h * .9, height: h * .55),
              ),
              if (img.isNotEmpty) LiveProgramImage(img, width: h * 16 / 9),
            ]),
          ),
        ),
        const SizedBox(width: CvSpace.s5),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
            Row(children: [
              Text('${_selRow + 1}', style: CvType.label(f).copyWith(color: CvColors.text3, fontFeatures: CvType.tabular)),
              const SizedBox(width: CvSpace.s2),
              Flexible(
                child: Text('${c['name']}',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.label(f).copyWith(color: CvColors.text2)),
              ),
              if (_favs.contains('${c['id']}')) ...[
                const SizedBox(width: CvSpace.s1),
                const Icon(Icons.star_rounded, size: CvSizes.iconSm, color: CvColors.gold),
              ],
              if (live) ...[
                const SizedBox(width: CvSpace.s2),
                CvStatusPill(tr('En direct'), tone: CvTone.accent),
              ],
              if (p != null && _recs.forProgram('${c['id']}', p) != null) ...[
                const SizedBox(width: CvSpace.s2),
                CvStatusPill(
                    LiveRecordings.status(_recs.forProgram('${c['id']}', p)!) == 'recording'
                        ? tr('Enregistre')
                        : tr('Enregistrement prévu'),
                    tone: CvTone.danger,
                    icon: Icons.fiber_manual_record_rounded),
              ],
            ]),
            const SizedBox(height: CvSpace.s1),
            Text(p == null ? tr('Pas d’information sur cette plage') : '${p['title']}',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.titleLg(f)),
            if (when.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(when,
                  maxLines: 1, style: CvType.caption(f).copyWith(color: CvColors.accent, fontFeatures: CvType.tabular)),
            ],
            if (desc.isNotEmpty) ...[
              const SizedBox(height: CvSpace.s1),
              Text(desc,
                  maxLines: f.isTv ? 2 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: CvType.caption(f).copyWith(color: CvColors.text2)),
            ],
            if (f.isTv) ...[
              const Spacer(),
              Text(
                  _digits.isNotEmpty
                      ? tr('Chaîne n° {d}…', {'d': _digits})
                      : '${tr('OK : {a}', {'a': live || p == null ? tr('regarder') : tr('détails, enregistrer')})} · '
                          '${tr('OK maintenu : Mes chaînes')} · '
                          '${live ? '${tr('Info : enregistrer')} · ' : ''}${tr('CH+/CH− : page')}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: CvType.caption(f).copyWith(color: _digits.isNotEmpty ? CvColors.accent : CvColors.text3)),
            ],
          ]),
        ),
      ]),
    );
  }

  Widget _bar(CvFormat f) {
    final langLabel = _lang == _allLang
        ? tr('Toutes les langues')
        : (_lang == _otherLang ? tr('Autres langues') : _langName(_lang));
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, e) {
        if (e is! KeyUpEvent && e.logicalKey == LogicalKeyboardKey.arrowDown && _rows.isNotEmpty) {
          _gridFocus.requestFocus();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: FocusTraversalGroup(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          child: Row(children: [
            Builder(
                builder: (ctx) => ValueListenableBuilder<double>(
                      valueListenable: _view,
                      builder: (_, v, __) => CvChip(
                        label: _dayLabel(v + 3600),
                        icon: Icons.schedule_rounded,
                        focusNode: _barFocus,
                        onSelected: (_) => _pickWhen(ctx),
                      ),
                    )),
            const SizedBox(width: CvSpace.s2),
            Builder(
                builder: (ctx) =>
                    CvChip(label: langLabel, icon: Icons.translate_rounded, onSelected: (_) => _pickLang(ctx))),
            const SizedBox(width: CvSpace.s2),
            Builder(
                builder: (ctx) => CvChip(
                      label: _country == _allCountries ? tr('Tous les pays') : trIf(_country),
                      icon: Icons.place_rounded,
                      onSelected: (_) => _pickCountry(ctx),
                    )),
            const SizedBox(width: CvSpace.s2),
            CvChip(
              label: tr('Mes chaînes'),
              icon: Icons.star_rounded,
              selected: _mine,
              count: _favs.isEmpty ? null : _favs.length,
              onSelected: (v) => _refilter(() => _mine = v),
            ),
            const SizedBox(width: CvSpace.s2),
            _query.isEmpty
                ? CvChip(label: tr('Chercher'), icon: Icons.search_rounded, onSelected: (_) => _search())
                : CvChip(label: tr('« {q} »', {'q': _query}), removable: true, onRemove: () => _refilter(() => _query = '')),
            const SizedBox(width: CvSpace.s2),
            Builder(
                builder: (ctx) =>
                    CvChip(label: tr('Aller à'), icon: Icons.swap_vert_rounded, onSelected: (_) => _pickJump(ctx))),
            if (!f.isPhone) ...[
              const SizedBox(width: CvSpace.s2),
              CvChip(label: tr('Actualiser'), icon: Icons.refresh_rounded, onSelected: (_) => _reloadAll()),
            ],
            const SizedBox(width: CvSpace.s3),
            Text(trn(_rows.length, '{n} chaîne', '{n} chaînes'),
                style: CvType.caption(f).copyWith(color: CvColors.text3)),
          ]),
        ),
      ),
    );
  }

  Widget _grid(CvFormat f) {
    final chanW = _chanW(f), rowH = _rowH(f), pps = _pps(f);
    return LayoutBuilder(builder: (context, c) {
      _trackW = math.max(100, c.maxWidth - chanW);
      final grid = Column(children: [
        // règle horaire
        SizedBox(
          height: _rulerH,
          child: Row(children: [
            SizedBox(
              width: chanW,
              child: ValueListenableBuilder<double>(
                valueListenable: _view,
                builder: (_, v, __) => Padding(
                  padding: const EdgeInsets.only(left: CvSpace.s2),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(_dayLabel(v + 60), style: CvType.label(f).copyWith(color: CvColors.text1)),
                  ),
                ),
              ),
            ),
            Expanded(
              child: ClipRect(
                child: ListenableBuilder(
                  listenable: Listenable.merge([_view, _nowN]),
                  builder: (_, __) => _ruler(f, pps),
                ),
              ),
            ),
          ]),
        ),
        const Divider(height: 1, thickness: 1, color: CvColors.stroke2),
        Expanded(
          child: Stack(children: [
            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragUpdate: (d) {
                final span = _trackW / pps;
                _view.value =
                    (_view.value - d.delta.dx / pps).clamp(_base.toDouble(), math.max(_base.toDouble(), _maxT - span));
              },
              child: ListView.builder(
                controller: _vc,
                itemExtent: rowH,
                itemCount: _rows.length,
                padding: EdgeInsets.only(bottom: MediaQuery.viewPaddingOf(context).bottom + CvSpace.s6),
                itemBuilder: (_, i) => ListenableBuilder(
                  listenable: Listenable.merge([_view, _rev, _nowN, _gridFocus]),
                  builder: (_, __) => _row(i, f, chanW, rowH, pps),
                ),
              ),
            ),
            // ligne MAINTENANT
            ListenableBuilder(
              listenable: Listenable.merge([_view, _nowN]),
              builder: (_, __) {
                final x = (_nowN.value - _view.value) * pps;
                if (x < 0 || x > _trackW) return const SizedBox.shrink();
                return Positioned(
                  left: chanW + x - 1,
                  top: 0,
                  bottom: 0,
                  child: const IgnorePointer(child: SizedBox(width: 2, child: ColoredBox(color: CvColors.accent))),
                );
              },
            ),
          ]),
        ),
      ]);
      return Focus(focusNode: _gridFocus, onKeyEvent: _onGridKey, child: grid);
    });
  }

  Widget _ruler(CvFormat f, double pps) {
    final v = _view.value;
    final span = _trackW / pps;
    final marks = <Widget>[];
    for (var t = (v ~/ 1800) * 1800; t < v + span; t += 1800) {
      if (t < v) continue;
      final x = (t - v) * pps;
      final onHour = t % 3600 == 0;
      marks.add(Positioned(
        left: x + 4,
        top: 0,
        bottom: 0,
        child: Center(
          child: Text(liveHm(t),
              style: (onHour ? CvType.label(f) : CvType.caption(f))
                  .copyWith(color: onHour ? CvColors.text1 : CvColors.text3, fontFeatures: CvType.tabular)),
        ),
      ));
      marks.add(Positioned(
          left: x, bottom: 0, child: Container(width: 1, height: onHour ? 10 : 5, color: CvColors.stroke3)));
    }
    final nx = (_nowN.value - v) * pps;
    if (nx >= 0 && nx <= _trackW) {
      marks.add(Positioned(
        left: math.max(0, nx - 30),
        top: 6,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: const BoxDecoration(color: CvColors.accent, borderRadius: CvRadius.brXs),
          child: Text(liveHm(_nowN.value),
              style: CvType.badge(f).copyWith(color: CvColors.accentInk, fontFeatures: CvType.tabular)),
        ),
      ));
    }
    return Stack(clipBehavior: Clip.hardEdge, children: marks);
  }

  Widget _row(int i, CvFormat f, double chanW, double rowH, double pps) {
    if (i >= _rows.length) return const SizedBox.shrink();
    final c = _rows[i];
    final id = '${c['id']}';
    final sel = i == _selRow;
    final focused = _gridFocus.hasFocus;
    final fav = _favs.contains(id);
    final v = _view.value, span = _trackW / pps, end = v + span;
    final now = _nowN.value;
    final blocks = <Widget>[];
    for (final p in _progs[id] ?? const <Map<String, dynamic>>[]) {
      final s = _n(p['start']), e = _n(p['end']);
      if (e <= v || s >= end) continue;
      final left = (math.max(s, v) - v) * pps;
      final w = (math.min(e.toDouble(), end + 600) - math.max(s, v)) * pps - 3;
      if (w < 4) continue;
      final isSel = sel && s <= _selT && _selT < e;
      final live = s <= now && now < e, past = e <= now;
      final inv = isSel && (focused || !f.isTv); // téléphone : le choisi est blanc
      final rec = _recs.forProgram(id, p);
      final Color bg = inv ? CvColors.cta : (isSel ? CvColors.surface3 : (live ? CvColors.surface2 : CvColors.surface1));
      final Color fg = inv ? CvColors.ctaInk : (past ? CvColors.text3 : CvColors.text1);
      final Color fg2 = inv ? CvColors.ctaInk : CvColors.text3;
      blocks.add(Positioned(
        left: left + 1,
        top: 3,
        bottom: 3,
        width: w,
        child: GestureDetector(
          onTap: () {
            _select(i, math.max(s, v));
            if (!f.isTv) _showProgram(c, p);
          },
          child: Container(
            decoration: BoxDecoration(
              color: bg,
              borderRadius: CvRadius.brSm,
              border: isSel && !focused ? Border.all(color: CvColors.accent) : null,
            ),
            clipBehavior: Clip.hardEdge,
            padding: const EdgeInsets.symmetric(horizontal: CvSpace.s2),
            child: Row(children: [
              if (live && !inv)
                Container(
                    width: 3,
                    height: rowH * .5,
                    margin: const EdgeInsets.only(right: CvSpace.s2),
                    decoration: BoxDecoration(color: CvColors.accent, borderRadius: BorderRadius.circular(2))),
              if (rec != null)
                Container(
                  width: 9,
                  height: 9,
                  margin: const EdgeInsets.only(right: CvSpace.s1 + 2),
                  decoration: BoxDecoration(
                    color: CvColors.liveText,
                    shape: BoxShape.circle,
                    border: inv ? Border.all(color: CvColors.ctaInk, width: 1.5) : null,
                  ),
                ),
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${p['title'] ?? ''}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.label(f).copyWith(color: fg, height: 1.15)),
                  if (w > 70)
                    Text(live ? liveLeft(e) : '${liveHm(s)} – ${liveHm(e)}',
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        style: CvType.caption(f).copyWith(color: fg2, height: 1.15, fontFeatures: CvType.tabular)),
                ]),
              ),
            ]),
          ),
        ),
      ));
    }
    final numW = f.isPhone ? 0.0 : 30.0;
    final selChan = sel && focused;
    return Row(children: [
      // colonne de la chaîne : n°, logo, nom (toucher = regarder, appui long = Mes chaînes)
      GestureDetector(
        onTap: () => playLiveChannel(context, _api, c),
        onLongPress: () => _toggleFav(c),
        child: Container(
          width: chanW,
          height: rowH,
          padding: const EdgeInsets.only(right: CvSpace.s1),
          decoration: BoxDecoration(
            color: selChan ? CvColors.surface3 : CvColors.bg,
            border: Border(
              left: BorderSide(color: sel ? CvColors.accent : Colors.transparent, width: 3),
              bottom: const BorderSide(color: CvColors.stroke1),
            ),
          ),
          child: Row(children: [
            if (numW > 0)
              SizedBox(
                width: numW,
                child: Text('${i + 1}',
                    textAlign: TextAlign.right,
                    style: CvType.caption(f)
                        .copyWith(color: sel ? CvColors.text1 : CvColors.text3, fontFeatures: CvType.tabular)),
              ),
            const SizedBox(width: CvSpace.s2),
            LiveLogo('${c['logo'] ?? ''}', width: f.isPhone ? 34 : 52, height: rowH - 16),
            const SizedBox(width: CvSpace.s2),
            Expanded(
              child: Text('${c['name']}',
                  maxLines: f.isPhone ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: (f.isPhone ? CvType.caption(f) : CvType.label(f))
                      .copyWith(color: sel ? CvColors.text1 : CvColors.text2)),
            ),
            if (fav) const Icon(Icons.star_rounded, size: 14, color: CvColors.gold),
          ]),
        ),
      ),
      Expanded(
        child: Container(
          height: rowH,
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: CvColors.stroke1))),
          child: Stack(clipBehavior: Clip.hardEdge, children: blocks),
        ),
      ),
    ]);
  }

  // Fiche d'une émission : image, chaîne, horaire, résumé + Regarder / Mes chaînes.
  void _showProgram(Map<String, dynamic> c, Map<String, dynamic> p) {
    final s = _n(p['start']), e = _n(p['end']);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final live = s <= now && now < e;
    final past = e <= now;
    final desc = '${p['description'] ?? ''}';
    final fav = _favs.contains('${c['id']}');
    final rec = _recs.forProgram('${c['id']}', p);
    final rule = _recs.ruleFor('${c['id']}', '${p['title'] ?? ''}');
    CvSheet.show<void>(
      context,
      builder: (ctx) {
        final f = CvTokens.of(ctx).format;
        final pic = '${p['image'] ?? ''}';
        return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (pic.isNotEmpty) ...[
            ClipRRect(
              borderRadius: CvRadius.brMd,
              child: SizedBox(height: f.isTv ? 150 : 170, child: LiveProgramImage(pic, width: 640)),
            ),
            const SizedBox(height: CvSpace.s4),
          ],
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            LiveLogo('${c['logo'] ?? ''}', width: 72, height: 48),
            const SizedBox(width: CvSpace.s3),
            Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${c['name']}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text2)),
              const SizedBox(height: CvSpace.s1),
              Text('${p['title'] ?? ''}', maxLines: 3, overflow: TextOverflow.ellipsis, style: CvType.titleLg(f)),
              const SizedBox(height: CvSpace.s2),
              Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s1, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (live)
                  CvStatusPill(CvLang.isEn ? 'On now' : 'En cours', tone: CvTone.accent)
                else if (past)
                  CvStatusPill(tr('Déjà passé'))
                else
                  CvStatusPill(_dayLabel(s), tone: CvTone.neutral),
                Text('${liveHm(s)} – ${liveHm(e)}${live ? ' · ${liveLeft(e)}' : ''}',
                    style: CvType.caption(f).copyWith(color: CvColors.text2)),
                if (rec != null)
                  CvStatusPill(LiveRecordings.status(rec) == 'recording' ? tr('Enregistre') : tr('Enregistrement prévu'),
                      tone: CvTone.danger, icon: Icons.fiber_manual_record_rounded),
                if (rule != null) CvStatusPill(tr('Toujours enregistrée'), icon: Icons.repeat_rounded),
              ]),
            ])),
          ]),
          if (desc.isNotEmpty) ...[
            const SizedBox(height: CvSpace.s4),
            Text(desc, maxLines: 6, overflow: TextOverflow.ellipsis, style: CvType.body(f).copyWith(color: CvColors.text2)),
          ],
          const SizedBox(height: CvSpace.s6),
          CvButton.play(
            label: live ? tr('Regarder en direct') : tr('Regarder la chaîne'),
            icon: Icons.live_tv_rounded,
            expand: true,
            autofocus: live || past || rec != null,
            onPressed: () {
              Navigator.of(ctx).pop();
              playLiveChannel(context, _api, c);
            },
          ),
          if (!past) ...[
            const SizedBox(height: CvSpace.s2),
            if (rec != null)
              CvButton.danger(
                label: LiveRecordings.status(rec) == 'recording'
                    ? tr('Arrêter l’enregistrement')
                    : tr('Annuler l’enregistrement'),
                icon: LiveRecordings.status(rec) == 'recording' ? Icons.stop_rounded : Icons.close_rounded,
                expand: true,
                onPressed: () {
                  Navigator.of(ctx).pop();
                  cancelRecording(context, _api, rec, confirm: LiveRecordings.status(rec) == 'recording');
                },
              )
            else
              CvButton.accent(
                label: live ? tr('Enregistrer jusqu’à la fin') : (CvLang.isEn ? 'Record' : 'Enregistrer'),
                icon: Icons.fiber_manual_record_rounded,
                expand: true,
                autofocus: !live,
                onPressed: () {
                  Navigator.of(ctx).pop();
                  recordProgram(context, _api, c, p);
                },
              ),
            const SizedBox(height: CvSpace.s2),
            rule != null
                ? CvButton.secondary(
                    label: tr('Ne plus toujours enregistrer'),
                    icon: Icons.repeat_rounded,
                    expand: true,
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      stopRule(context, _api, rule);
                    },
                  )
                : CvButton.secondary(
                    label: tr('Toujours enregistrer cette émission'),
                    icon: Icons.repeat_rounded,
                    expand: true,
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      recordProgram(context, _api, c, p, series: true);
                    },
                  ),
          ],
          const SizedBox(height: CvSpace.s2),
          CvButton.secondary(
            label: fav ? tr('Retirer de Mes chaînes') : tr('Ajouter à Mes chaînes'),
            icon: fav ? Icons.star_border_rounded : Icons.star_rounded,
            expand: true,
            onPressed: () {
              Navigator.of(ctx).pop();
              _toggleFav(c);
            },
          ),
        ]);
      },
    );
  }
}
