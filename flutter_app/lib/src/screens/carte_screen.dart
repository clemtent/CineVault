import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../app_state.dart';
import '../design/cv_sections.dart';
import '../i18n.dart';

/// Carte du cinéma mondial : passeport des pays d'origine de tes films vus.
class CarteScreen extends StatefulWidget {
  const CarteScreen({super.key});
  @override
  State<CarteScreen> createState() => _CarteScreenState();
}

class _CarteScreenState extends State<CarteScreen> {
  bool _loaded = false;
  List<Map<String, dynamic>> _explored = [];
  int _films = 0;

  // Grands pays de cinéma à « découvrir » si pas encore explorés.
  static const _major = {
    'US': 'États-Unis', 'FR': 'France', 'GB': 'Royaume-Uni', 'JP': 'Japon',
    'KR': 'Corée du Sud', 'IN': 'Inde', 'DE': 'Allemagne', 'IT': 'Italie',
    'ES': 'Espagne', 'CN': 'Chine', 'CA': 'Canada', 'AU': 'Australie',
    'BR': 'Brésil', 'MX': 'Mexique', 'RU': 'Russie', 'SE': 'Suède',
    'DK': 'Danemark', 'BE': 'Belgique', 'NL': 'Pays-Bas', 'AR': 'Argentine',
    'HK': 'Hong Kong', 'IR': 'Iran', 'NO': 'Norvège', 'PL': 'Pologne',
    'TR': 'Turquie', 'TH': 'Thaïlande', 'IE': 'Irlande', 'NZ': 'Nouvelle-Zélande',
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = context.read<AppState>().api;
    final d = api == null ? null : await api.countries();
    if (!mounted) return;
    setState(() {
      _explored = ((d?['countries'] as List?) ?? [])
          .whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      _films = (d?['films'] is num) ? (d!['films'] as num).toInt() : 0;
      _loaded = true;
    });
  }

  String _flag(String code) {
    if (code.length != 2) return '🏳️';
    return code.toUpperCase().codeUnits
        .map((c) => String.fromCharCode(0x1F1E6 + c - 65)).join();
  }

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final exploredCodes = _explored.map((c) => '${c['code']}').toSet();
    final toDiscover = _major.entries.where((e) => !exploredCodes.contains(e.key)).toList();

    return CvPage(
      title: tr('Cinéma mondial'),
      maxWidth: 900,
      children: !_loaded
          ? [const CvSkeleton(height: 180, radius: CvRadius.lg)]
          : [
              // En-tête : nombre de pays explorés (chiffre éditorial).
              Container(
                padding: EdgeInsets.symmetric(vertical: CvSpace.s6, horizontal: CvSpace.padInner(f)),
                decoration: BoxDecoration(
                  borderRadius: CvRadius.brLg,
                  border: Border.all(color: CvColors.stroke1),
                  gradient: const RadialGradient(
                    center: Alignment(-0.6, -0.8),
                    radius: 1.4,
                    colors: [CvColors.accentSoft, CvColors.surface1],
                  ),
                ),
                child: Column(children: [
                  const Icon(Icons.public_rounded, color: CvColors.accent, size: CvSizes.iconXl),
                  const SizedBox(height: CvSpace.s2),
                  Text('${_explored.length}', style: CvType.numeral(f).copyWith(color: CvColors.text1,
                      fontFeatures: const [FontFeature.tabularFigures()])),
                  Text(trn(_explored.length, 'pays exploré', 'pays explorés'), style: CvType.titleLg(f)),
                  const SizedBox(height: CvSpace.s1),
                  Text(trn(_films, '{n} film parcouru à travers le monde', '{n} films parcourus à travers le monde'),
                      style: CvType.bodySm(f).copyWith(color: CvColors.text2)),
                ]),
              ),
              if (_explored.isEmpty)
                CvEmpty(icon: Icons.flag_outlined, title: tr('Ta carte est encore vide'),
                    message: tr("Termine des films : chaque pays d'origine débloque un drapeau."))
              else ...[
                CvSectionTitle(tr('Tes pays')),
                Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
                  for (final c in _explored) _countryChip('${c['code']}', '${c['name']}',
                      count: (c['count'] is num) ? (c['count'] as num).toInt() : 0, explored: true, f: f),
                ]),
              ],
              if (toDiscover.isNotEmpty) ...[
                CvSectionTitle(tr('À découvrir')),
                Wrap(spacing: CvSpace.s2, runSpacing: CvSpace.s2, children: [
                  for (final e in toDiscover) _countryChip(e.key, trIf(e.value), count: 0, explored: false, f: f),
                ]),
              ],
            ],
    );
  }

  // Pastille de pays : drapeau (contenu) + nom + compteur ; exploré = vert « vu ».
  Widget _countryChip(String code, String name, {required int count, required bool explored, required CvFormat f}) {
    return Container(
      height: CvSizes.chipHeight(f),
      padding: const EdgeInsets.symmetric(horizontal: CvSizes.chipPadX),
      decoration: BoxDecoration(
        color: explored ? CvColors.watchedSoft : CvColors.surface2,
        borderRadius: CvRadius.brPill,
        border: Border.all(color: explored ? CvColors.watched.withValues(alpha: 0.4) : CvColors.stroke1),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(_flag(code), style: CvType.title(f).copyWith(color: explored ? null : CvColors.text3)),
        const SizedBox(width: CvSpace.s2),
        Text(name, style: CvType.label(f).copyWith(color: explored ? CvColors.text1 : CvColors.text2)),
        if (explored && count > 0) ...[
          const SizedBox(width: CvSpace.s2),
          Text('$count', style: CvType.caption(f).copyWith(color: CvColors.watched,
              fontFeatures: const [FontFeature.tabularFigures()])),
        ],
      ]),
    );
  }
}
