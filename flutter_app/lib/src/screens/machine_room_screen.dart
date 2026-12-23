import '../i18n.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../design/cv_sections.dart';
import 'send_to_device.dart' show deviceIcon, kindLabel;

/// La Salle des machines — tableau de bord admin en temps réel : GPU, processeur,
/// mémoire, appareils du foyer, flux de transcodage, partages NAS. Sondage toutes les
/// 3 s ; la pastille d'en-tête dit « EN DIRECT » (ou « HORS LIGNE » si le dernier
/// sondage a échoué). Couleurs de charge = signaux (accent → avertissement → erreur).
class MachineRoomScreen extends StatefulWidget {
  const MachineRoomScreen({super.key});
  @override
  State<MachineRoomScreen> createState() => _MachineRoomScreenState();
}

class _MachineRoomScreenState extends State<MachineRoomScreen> {
  Timer? _poll;
  Map<String, dynamic> _d = {};
  bool _first = true;
  bool _lastFailed = false;
  bool _inFlight = false;

  @override
  void initState() {
    super.initState();
    _refresh();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _refresh());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_inFlight) return;
    final api = context.read<AppState>().api;
    if (api == null) return;
    _inFlight = true;
    Map<String, dynamic> d = const {};
    try { d = await api.machineRoom(); } catch (_) {}
    _inFlight = false;
    if (!mounted) return;
    setState(() {
      _lastFailed = d.isEmpty;
      if (d.isNotEmpty) _d = d;
      _first = false;
    });
  }

  Color _load(double pct) => CvMeter.colorFor(pct / 100);

  @override
  Widget build(BuildContext context) {
    final f = CvTokens.of(context).format;
    final gpu = (_d['gpu'] as Map?)?.cast<String, dynamic>() ?? {};
    final sys = (_d['system'] as Map?)?.cast<String, dynamic>() ?? {};
    final devices = (_d['devices'] as List?) ?? const [];
    final streams = (_d['streams'] as List?) ?? const [];
    final shares = (_d['shares'] as List?) ?? const [];

    return CvPage(
      title: tr('La Salle des machines'),
      maxWidth: 960,
      actions: [
        Center(
          child: _lastFailed
              ? const CvStatusPill('Hors ligne', tone: CvTone.danger, icon: Icons.cloud_off_rounded)
              : const CvStatusPill('En direct', tone: CvTone.success, icon: Icons.circle),
        ),
      ],
      children: _first
          ? [
              const CvSkeleton(height: 190, radius: CvRadius.lg),
              const SizedBox(height: CvSpace.s3),
              Row(children: const [
                Expanded(child: CvSkeleton(height: 130, radius: CvRadius.lg)),
                SizedBox(width: CvSpace.s3),
                Expanded(child: CvSkeleton(height: 130, radius: CvRadius.lg)),
              ]),
            ]
          : _d.isEmpty
              ? [CvError(message: tr('Le serveur ne renvoie pas son état.'), onRetry: _refresh)]
              : [
                  _gpuCard(gpu, f),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(child: _statCard(f,
                        icon: Icons.memory_rounded, label: tr('Processeur'),
                        pct: (sys['cpu_pct'] as num?)?.toDouble() ?? 0,
                        sub: tr('{n} cœurs', {'n': sys['cpu_cores'] ?? '?'}))),
                    SizedBox(width: CvSpace.cardGap(f)),
                    Expanded(child: _statCard(f,
                        icon: Icons.developer_board_rounded, label: tr('Mémoire'),
                        pct: (sys['ram_pct'] as num?)?.toDouble() ?? 0,
                        sub: '${cvBytes((sys['ram_used'] as num?) ?? 0)} / ${cvBytes((sys['ram_total'] as num?) ?? 0)}')),
                  ]),
                  _transcodeCard(streams, f),
                  _devicesCard(devices, f),
                  _sharesCard(shares, f),
                  const SizedBox(height: CvSpace.s2),
                  Center(child: Text('${sys['os'] ?? ''} · ${sys['hostname'] ?? ''}',
                      style: CvType.caption(f).copyWith(color: CvColors.text3))),
                ],
    );
  }

  // ── GPU (carte vedette) ────────────────────────────────────────────────────
  Widget _gpuCard(Map<String, dynamic> gpu, CvFormat f) {
    if (gpu['present'] != true) {
      return CvGroupCard(children: [
        CvSettingTile(icon: Icons.videogame_asset_off_outlined, title: tr('GPU non détecté'),
            subtitle: tr('Le transcodage passe par le processeur')),
      ]);
    }
    final util = (gpu['util'] as num?)?.toDouble() ?? 0;
    final enc = (gpu['enc'] as num?)?.toDouble() ?? 0;
    final dec = (gpu['dec'] as num?)?.toDouble() ?? 0;
    final memU = (gpu['mem_used'] as num?)?.toDouble() ?? 0;
    final memT = (gpu['mem_total'] as num?)?.toDouble() ?? 1;
    final temp = (gpu['temp'] as num?)?.toDouble() ?? 0;
    final memPct = memT > 0 ? memU * 100 / memT : 0.0;
    return CvGroupCard(
      title: '${gpu['name'] ?? 'GPU'}',
      trailing: Padding(
        padding: const EdgeInsets.only(right: CvSpace.s2),
        child: CvStatusPill('${temp.round()} °C',
            tone: temp >= 80 ? CvTone.danger : (temp >= 68 ? CvTone.warning : CvTone.neutral),
            icon: Icons.thermostat_rounded),
      ),
      padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), CvSpace.s2, CvSpace.padInner(f), CvSpace.padInner(f)),
      children: [
        Row(children: [
          _ring(util, f),
          const SizedBox(width: CvSpace.s5),
          Expanded(child: Column(children: [
            _labeledBar('Charge', util, f),
            const SizedBox(height: CvSpace.s3),
            _labeledBar('Encodage (NVENC)', enc, f),
            const SizedBox(height: CvSpace.s3),
            _labeledBar(tr('Décodage'), dec, f),
          ])),
        ]),
        const SizedBox(height: CvSpace.s4),
        Row(children: [
          Text(tr('Mémoire vidéo'), style: CvType.caption(f).copyWith(color: CvColors.text2)),
          const Spacer(),
          Text('${cvBytes(memU * 1024 * 1024)} / ${cvBytes(memT * 1024 * 1024)}',
              style: CvType.caption(f).copyWith(color: CvColors.text1)),
        ]),
        const SizedBox(height: CvSpace.s2),
        CvMeter(value: memPct / 100),
      ],
    );
  }

  Widget _ring(double util, CvFormat f) {
    final s = f.isTv ? 96.0 : 80.0;
    return SizedBox(
      width: s, height: s,
      child: Stack(alignment: Alignment.center, children: [
        SizedBox(width: s, height: s, child: CircularProgressIndicator(
          value: (util / 100).clamp(0.0, 1.0), strokeWidth: 8,
          backgroundColor: CvColors.progressTrack,
          valueColor: AlwaysStoppedAnimation(_load(util)),
        )),
        Text('${util.round()} %', style: CvType.title(f).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
      ]),
    );
  }

  Widget _labeledBar(String label, double pct, CvFormat f) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Text(label, style: CvType.caption(f).copyWith(color: CvColors.text2)),
            const Spacer(),
            Text('${pct.round()} %', style: CvType.caption(f).copyWith(color: CvColors.text1,
                fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
          const SizedBox(height: CvSpace.s1),
          CvMeter(value: pct / 100),
        ],
      );

  // ── Processeur / mémoire ────────────────────────────────────────────────────
  Widget _statCard(CvFormat f, {required IconData icon, required String label, required double pct, required String sub}) =>
      CvGroupCard(
        padding: EdgeInsets.all(CvSpace.padInner(f)),
        children: [
          Row(children: [
            Icon(icon, size: CvSizes.iconMd, color: CvColors.text2),
            const SizedBox(width: CvSpace.s2),
            Text(label.toUpperCase(), style: CvType.overline(f).copyWith(color: CvColors.text2)),
          ]),
          const SizedBox(height: CvSpace.s3),
          Text('${pct.round()} %', style: CvType.headline(f).copyWith(color: _load(pct),
              fontFeatures: const [FontFeature.tabularFigures()])),
          const SizedBox(height: CvSpace.s2),
          CvMeter(value: pct / 100),
          const SizedBox(height: CvSpace.s2),
          Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: CvType.caption(f).copyWith(color: CvColors.text2)),
        ],
      );

  Widget _count(int n) => Padding(
        padding: const EdgeInsets.only(right: CvSpace.s2),
        child: CvStatusPill('$n', tone: n > 0 ? CvTone.accent : CvTone.neutral),
      );

  // ── Transcodages actifs ─────────────────────────────────────────────────────
  Widget _transcodeCard(List streams, CvFormat f) => CvGroupCard(
        title: tr('Transcodages en cours'),
        trailing: _count(streams.length),
        children: streams.isEmpty
            ? [CvSettingTile(icon: Icons.check_circle_outline_rounded,
                title: tr('Aucun'), subtitle: tr('Tout le monde est en lecture directe'))]
            : [
                for (final s in streams)
                  Builder(builder: (_) {
                    final m = Map<String, dynamic>.from(s as Map);
                    return CvSettingTile(icon: Icons.movie_filter_outlined, title: '${m['file'] ?? ''}', value: '${m['ip'] ?? ''}');
                  }),
              ],
      );

  // ── Appareils du foyer ──────────────────────────────────────────────────────
  Widget _devicesCard(List devices, CvFormat f) => CvGroupCard(
        title: tr('Appareils du foyer'),
        trailing: _count(devices.where((d) => (d as Map)['online'] == true).length),
        children: devices.isEmpty
            ? [CvSettingTile(icon: Icons.devices_other_outlined, title: tr('Aucun appareil enregistré'))]
            : [
                for (final d in devices)
                  Builder(builder: (_) {
                    final m = Map<String, dynamic>.from(d as Map);
                    final online = m['online'] == true;
                    final now = m['now'] is Map ? Map<String, dynamic>.from(m['now'] as Map) : null;
                    final playing = now != null && '${now['title'] ?? ''}'.isNotEmpty;
                    return CvSettingTile(
                      icon: deviceIcon('${m['kind']}'),
                      title: '${m['name'] ?? 'Appareil'}',
                      subtitle: playing
                          ? tr('En lecture · {now}', {'now': now['title']})
                          : online
                              ? tr('{kind} · {m} · disponible', {'kind': kindLabel('${m['kind']}'), 'm': m['username'] ?? ''})
                              : tr('Hors ligne{mins_ago}', {'mins_ago': (m['mins_ago'] ?? 0) > 0 ? tr(' · il y a {m} min', {'m': m['mins_ago']}) : ''}),
                      trailing: CvStatusPill(online ? (playing ? 'Lecture' : tr('En ligne')) : 'Hors ligne',
                          tone: online ? (playing ? CvTone.accent : CvTone.success) : CvTone.neutral),
                    );
                  }),
              ],
      );

  // ── Partages NAS ────────────────────────────────────────────────────────────
  Widget _sharesCard(List shares, CvFormat f) => CvGroupCard(
        title: tr('Partages NAS'),
        trailing: Padding(
          padding: const EdgeInsets.only(right: CvSpace.s2),
          child: Text(tr('{true}/{shares} en ligne', {'true': shares.where((s) => (s as Map)['online'] == true).length, 'shares': shares.length}),
              style: CvType.caption(f).copyWith(color: CvColors.text2)),
        ),
        padding: EdgeInsets.fromLTRB(CvSpace.padInner(f), 0, CvSpace.padInner(f), CvSpace.padInner(f)),
        children: [
          for (final s in shares)
            Builder(builder: (_) {
              final m = Map<String, dynamic>.from(s as Map);
              final online = m['online'] == true;
              final pct = (m['pct'] as num?)?.toDouble() ?? 0;
              return Padding(
                padding: const EdgeInsets.only(top: CvSpace.s3),
                child: Row(children: [
                  Icon(online ? Icons.storage_rounded : Icons.cloud_off_rounded, size: CvSizes.iconSm,
                      color: online ? CvColors.text2 : CvColors.warning),
                  const SizedBox(width: CvSpace.s2),
                  SizedBox(width: 72, child: Text('${m['name']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: CvType.bodySm(f).copyWith(fontWeight: FontWeight.w600))),
                  Expanded(child: online ? CvMeter(value: pct / 100) : const SizedBox(height: 6)),
                  const SizedBox(width: CvSpace.s3),
                  SizedBox(width: 104, child: Text(
                      online ? '${cvBytes((m['free'] as num?) ?? 0)} libres' : tr('hors ligne'),
                      textAlign: TextAlign.right,
                      style: CvType.caption(f).copyWith(color: online ? CvColors.text2 : CvColors.warning))),
                ]),
              );
            }),
        ],
      );
}
