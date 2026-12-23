import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'i18n.dart';
import 'regie_theme.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Composants partagés de la console. Toutes les pages passent par ici :
// une carte, une pastille, un titre de section, un état vide… identiques.
// ═══════════════════════════════════════════════════════════════════════════

const tabular = [FontFeature.tabularFigures()];

/// Carte standard (surface `panel`, filet, rayon 12).
Widget box(Widget child, {double padding = 20, Color? color, Color? border}) =>
    Container(
      width: double.infinity,
      padding: EdgeInsets.all(padding),
      decoration: BoxDecoration(
        color: color ?? panel,
        border: Border.all(color: border ?? line),
        borderRadius: BorderRadius.circular(radiusMd),
      ),
      child: child,
    );

Widget dot(Color color, {double size = 8}) => Container(
  width: size,
  height: size,
  decoration: BoxDecoration(
    color: color,
    shape: BoxShape.circle,
    boxShadow: [BoxShadow(color: color.withValues(alpha: .45), blurRadius: 6)],
  ),
);

/// Pastille d'état : texte coloré sur fond teinté.
Widget pill(String text, Color color, {IconData? icon}) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
  decoration: BoxDecoration(
    color: color.withValues(alpha: .12),
    border: Border.all(color: color.withValues(alpha: .28)),
    borderRadius: BorderRadius.circular(999),
  ),
  child: Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (icon != null) ...[
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 5),
      ],
      Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          height: 1.1,
        ),
      ),
    ],
  ),
);

Widget progress(double value, [Color color = accent]) => Builder(
  builder: (context) {
    final target = value.isFinite ? value.clamp(0.0, 1.0).toDouble() : 0.0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radiusXs),
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: target, end: target),
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : motionStandard,
        curve: motionCurve,
        builder: (_, fraction, _) => LinearProgressIndicator(
          value: fraction,
          color: color,
          backgroundColor: raisedHi,
          minHeight: 4,
        ),
      ),
    );
  },
);

/// Titre de section : titre + sous-titre facultatif + action facultative.
Widget section(
  String title,
  String subtitle, {
  VoidCallback? action,
  Widget? trailing,
}) => Row(
  crossAxisAlignment: CrossAxisAlignment.center,
  children: [
    Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              letterSpacing: -.1,
            ),
          ),
          if (subtitle.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(subtitle, style: const TextStyle(color: muted, fontSize: 12)),
          ],
        ],
      ),
    ),
    ?trailing,
    if (action != null)
      IconButton(
        tooltip: tr('Voir le détail'),
        onPressed: action,
        icon: const Icon(Icons.arrow_outward_rounded, color: muted, size: 18),
      ),
  ],
);

/// État vide homogène : icône dans un cercle + message.
Widget empty(String message, {IconData icon = Icons.sensors_off_rounded}) =>
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: const BoxDecoration(
                color: raised,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: subtle, size: 22),
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: muted, fontSize: 13),
            ),
          ],
        ),
      ),
    );

/// Pastille d'icône colorée (lignes de liste).
Widget iconBadge(IconData icon, Color tone, {double size = 40}) => Container(
  width: size,
  height: size,
  decoration: BoxDecoration(
    color: tone.withValues(alpha: .12),
    borderRadius: BorderRadius.circular(radiusSm + 2),
  ),
  child: Icon(icon, color: tone, size: size * .5),
);

/// Bandeau d'information / d'avertissement / d'erreur.
Widget notice(
  String message, {
  Color tone = warning,
  IconData icon = Icons.warning_amber_rounded,
  Widget? action,
}) => Container(
  padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
  decoration: BoxDecoration(
    color: tone.withValues(alpha: .10),
    border: Border.all(color: tone.withValues(alpha: .30)),
    borderRadius: BorderRadius.circular(radiusMd),
  ),
  child: Row(
    children: [
      Icon(icon, size: 18, color: tone),
      const SizedBox(width: 10),
      Expanded(
        child: Text(
          message,
          style: TextStyle(color: tone, fontSize: 13, height: 1.35),
        ),
      ),
      ?action,
    ],
  ),
);

/// Ligne « libellé : valeur » dans une carte.
Widget keyValue(String label, String value, {Color? valueColor}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 6),
  child: Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 170,
        child: Text(label, style: const TextStyle(color: muted, fontSize: 13)),
      ),
      Expanded(
        child: Text(
          value,
          style: TextStyle(
            fontSize: 13,
            color: valueColor ?? foreground,
            fontFeatures: tabular,
          ),
        ),
      ),
    ],
  ),
);

/// Boîte de confirmation pour les actions qui coupent un service.
Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool destructive = true,
  IconData icon = Icons.warning_amber_rounded,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: Icon(icon, color: destructive ? red : accent, size: 28),
      title: Text(title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Text(
          message,
          style: const TextStyle(color: muted, height: 1.45),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(tr('Annuler')),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: red,
                  foregroundColor: const Color(0xFF1A0505),
                )
              : null,
          autofocus: true,
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return result == true;
}

/// Marque CinéVault : le vrai logo, avec repli si l'image manque.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 34});
  final double size;
  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      decoration: BoxDecoration(
        gradient: goldGradient,
        borderRadius: BorderRadius.circular(radiusSm),
      ),
      alignment: Alignment.center,
      child: Icon(Icons.play_arrow_rounded, size: size * .65, color: goldInk),
    );
    return SizedBox(
      width: size,
      height: size,
      child: Image.asset(
        logoAsset,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        excludeFromSemantics: true,
        frameBuilder: (_, child, frame, synchronous) =>
            frame == null && !synchronous ? fallback : child,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Formats (unités binaires, virgule décimale française)
// ═══════════════════════════════════════════════════════════════════════════

// En anglais : point décimal, « 42% » collé, unités GB/MiB… (le français ne change pas).
String decimal(double value, [int digits = 1]) => RegieLang.isEn
    ? value.toStringAsFixed(digits)
    : value.toStringAsFixed(digits).replaceAll('.', ',');

String percent(dynamic value) =>
    '${(value is num ? value.toDouble() : 0).toStringAsFixed(0)}${RegieLang.isEn ? '' : ' '}%';

String diskSpace(double amount) => switch (amount) {
  >= 1e12 => '${decimal(amount / 1e12)} ${cvUnit('To')}',
  >= 1e9 => '${decimal(amount / 1e9)} ${cvUnit('Go')}',
  >= 1e6 => '${decimal(amount / 1e6)} ${cvUnit('Mo')}',
  >= 1e3 => '${decimal(amount / 1e3)} ${cvUnit('ko')}',
  _ => '${decimal(amount, 0)} ${cvUnit('o')}',
};

String bytes(double n) => n >= 1073741824
    ? '${(n / 1073741824).toStringAsFixed(1)} ${cvUnit('Gio')}'
    : n >= 1048576
    ? '${(n / 1048576).toStringAsFixed(1)} ${cvUnit('Mio')}'
    : n >= 1024
    ? '${(n / 1024).toStringAsFixed(0)} ${cvUnit('Kio')}'
    : '${n.toStringAsFixed(0)} ${cvUnit('o')}';

/// Position de lecture (m:ss) ou durée longue (h min).
String duration(double n) {
  final s = n.toInt();
  return s >= 3600
      ? '${s ~/ 3600} h ${((s % 3600) ~/ 60).toString().padLeft(2, '0')} min'
      : '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

String time(double ts) {
  final date = DateTime.fromMillisecondsSinceEpoch((ts * 1000).toInt());
  return '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}:${date.second.toString().padLeft(2, '0')}';
}

String laneName(String name) =>
    {
      'interactive': tr('Interface & navigation'),
      'playback': tr('Lecture & préparation'),
      'events': tr('Événements en direct'),
      'work': tr('Recherches & administration'),
      'metadata': tr('Métadonnées des médias'),
      'artwork': tr('Images & ressources'),
    }[name] ??
    name;

String jobName(String name) =>
    {
      'queued': tr('En attente'),
      'running': tr('En cours'),
      'done': tr('Terminé'),
      'error': tr('Échec'),
      'cancelled': tr('Annulé'),
    }[name] ??
    name;

/// Libellés des compteurs renvoyés par le serveur (dans la langue de Régie).
String counterName(String key) =>
    {
      'movies': tr('Films'),
      'series': tr('Séries'),
      'episodes': tr('Épisodes'),
      'music': tr('Musique'),
      'tracks': tr('Titres'),
      'albums': 'Albums',
      'artists': tr('Artistes'),
      'clips': 'Clips',
      'youtube': 'YouTube',
      'videos': tr('Vidéos'),
      'done': tr('Terminés'),
      'total': 'Total',
      'processed': tr('Traités'),
      'errors': tr('Erreurs'),
      'pending': tr('En attente'),
      'users': tr('Comptes'),
      'accounts': tr('Comptes'),
      'requests': tr('Demandes'),
      'channels': tr('Chaînes'),
      'radios': 'Radios',
      'playlists': tr('Listes de lecture'),
      'subtitles': tr('Sous-titres'),
    }[key] ??
    (key.isEmpty
        ? key
        : '${key[0].toUpperCase()}${key.substring(1).replaceAll('_', ' ')}');

/// Recherche sur les VALEURS d'un objet JSON (pas sur les noms de champs).
bool jsonMatches(dynamic value, String query) {
  if (query.isEmpty) return true;
  final needle = query.toLowerCase();
  bool visit(dynamic v) {
    if (v is Map) return v.values.any(visit);
    if (v is Iterable) return v.any(visit);
    return v != null && '$v'.toLowerCase().contains(needle);
  }

  return visit(value);
}

// ═══════════════════════════════════════════════════════════════════════════
// Graphique linéaire simple
// ═══════════════════════════════════════════════════════════════════════════

class GraphPainter extends CustomPainter {
  GraphPainter(
    this.values,
    this.color, {
    this.percent = false,
    this.reveal = 1,
  });
  final List<double> values;
  final Color color;
  final bool percent;
  final double reveal;
  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = lineSoft
      ..strokeWidth = 1;
    for (var i = 0; i < 4; i++) {
      final y = i * size.height / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    if (values.length < 2) return;
    final max = percent ? 100.0 : math.max(1.0, values.reduce(math.max) * 1.2);
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = i * size.width / (values.length - 1),
          y =
              size.height -
              values[i].clamp(0, max) / max * (size.height - 6) * reveal;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: .22), color.withValues(alpha: 0)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(GraphPainter oldDelegate) =>
      oldDelegate.values != values ||
      oldDelegate.reveal != reveal ||
      oldDelegate.color != color;
}

/// Historique réel en Mbit/s, avec axes et relevé précis sous le pointeur.
class NetworkHistoryChart extends StatefulWidget {
  const NetworkHistoryChart({
    super.key,
    required this.history,
    required this.upload,
    required this.download,
  });

  final List<Map<String, dynamic>> history;
  final dynamic upload;
  final dynamic download;

  @override
  State<NetworkHistoryChart> createState() => _NetworkHistoryChartState();
}

class _NetworkHistoryChartState extends State<NetworkHistoryChart> {
  double? _pointer;

  @override
  Widget build(BuildContext context) {
    final samples = [
      for (final sample in widget.history)
        if (sample['ts'] case final num timestamp
            when timestamp.isFinite && timestamp > 0)
          if (_mbps(sample['upload']) case final double up)
            if (_mbps(sample['download']) case final double down)
              (at: timestamp.toDouble(), up: up, down: down),
    ]..sort((left, right) => left.at.compareTo(right.at));

    final upload = _mbps(widget.upload);
    final download = _mbps(widget.download);
    final range = samples.length < 2 ? 0.0 : samples.last.at - samples.first.at;
    final active = samples.length < 2 || _pointer == null
        ? null
        : samples.reduce((left, right) {
            final position = samples.first.at + range * _pointer!;
            return (left.at - position).abs() < (right.at - position).abs()
                ? left
                : right;
          });
    final peak = samples.fold<double>(
      0,
      (value, sample) => math.max(value, math.max(sample.up, sample.down)),
    );
    final yStepBase = math
        .pow(10.0, (math.log(math.max(1, peak) / 3) / math.ln10).floor())
        .toDouble();
    final step = math.max(1, (peak / 3 / yStepBase).ceil()) * yStepBase;
    final last = samples.lastOrNull;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 21,
          runSpacing: 4,
          children: [
            _legend(
              tr('Envoi'),
              active?.up ?? upload ?? last?.up,
              accent,
              Icons.arrow_upward_rounded,
            ),
            _legend(
              tr('Réception'),
              active?.down ?? download ?? last?.down,
              blue,
              Icons.arrow_downward_rounded,
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (samples.length < 2 || range <= 0)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 23),
            child: Text(
              tr('En attente de mesures réseau.'),
              style: const TextStyle(color: muted),
            ),
          )
        else ...[
          Semantics(
            label: tr(
              'Historique réseau en mégabits par seconde, de {start} à {end}. Pointe {peak}.',
              {
                'start': time(samples.first.at),
                'end': time(samples.last.at),
                'peak': decimal(peak),
              },
            ),
            child: SizedBox(
              height: 92,
              child: Row(
                children: [
                  SizedBox(
                    width: 37,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (final interval in const [3, 2, 1, 0])
                          Text(
                            interval == 0
                                ? '0'
                                : decimal(step * interval, step >= 1 ? 0 : 1),
                            style: const TextStyle(
                              color: subtle,
                              fontSize: 10,
                              fontFeatures: tabular,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) => MouseRegion(
                        cursor: SystemMouseCursors.precise,
                        onHover: (event) {
                          if (constraints.maxWidth > 0) {
                            final fraction =
                                (event.localPosition.dx / constraints.maxWidth)
                                    .clamp(0.0, 1.0)
                                    .toDouble();
                            if (fraction != _pointer) {
                              setState(() => _pointer = fraction);
                            }
                          }
                        },
                        onExit: (_) => setState(() => _pointer = null),
                        child: SizedBox.expand(
                          child: CustomPaint(
                            painter: _NetworkPainter(samples, step * 3, active),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 5),
          Padding(
            padding: const EdgeInsets.only(left: 45),
            child: Row(
              children: [
                Text(
                  time(samples.first.at),
                  style: const TextStyle(
                    color: subtle,
                    fontSize: 11,
                    fontFeatures: tabular,
                  ),
                ),
                const Spacer(),
                if (active != null) ...[
                  Text(
                    time(active.at),
                    style: const TextStyle(
                      color: foreground,
                      fontSize: 11,
                      fontFeatures: tabular,
                    ),
                  ),
                  const Spacer(),
                ],
                Text(
                  time(samples.last.at),
                  style: const TextStyle(
                    color: subtle,
                    fontSize: 11,
                    fontFeatures: tabular,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  static double? _mbps(dynamic value) =>
      value is num && value.isFinite && value >= 0
      ? value.toDouble() * 8 / 1000000
      : null;

  Widget _legend(String label, double? value, Color tone, IconData icon) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 14, color: tone),
      const SizedBox(width: 5),
      Text(label, style: const TextStyle(color: muted, fontSize: 12)),
      const SizedBox(width: 6),
      Text(
        value == null ? '—' : '${decimal(value)} Mbit/s',
        style: const TextStyle(
          fontSize: 12,
          color: foreground,
          fontWeight: FontWeight.w700,
          fontFeatures: tabular,
        ),
      ),
    ],
  );
}

typedef _NetworkSample = ({double at, double up, double down});

class _NetworkPainter extends CustomPainter {
  const _NetworkPainter(this.samples, this.ceiling, this.active);

  final List<_NetworkSample> samples;
  final double ceiling;
  final _NetworkSample? active;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()..color = lineSoft;
    const inset = 6.0;
    final chartHeight = math.max(0.0, size.height - inset * 2);
    for (var division = 0; division <= 3; division++) {
      final y = inset + chartHeight * division / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    final plot = Rect.fromLTWH(0, inset, size.width, chartHeight);
    double xAt(_NetworkSample sample) =>
        plot.left +
        (sample.at - samples.first.at) /
            (samples.last.at - samples.first.at) *
            plot.width;
    double yAt(double value) => plot.bottom - value / ceiling * plot.height;

    void drawSeries(
      Color color,
      double Function(_NetworkSample) value, {
      bool fill = false,
    }) {
      final line = Path()
        ..moveTo(xAt(samples.first), yAt(value(samples.first)));
      for (final sample in samples.skip(1)) {
        line.lineTo(xAt(sample), yAt(value(sample)));
      }
      if (fill) {
        canvas.drawPath(
          Path.from(line)
            ..lineTo(plot.right, plot.bottom)
            ..lineTo(plot.left, plot.bottom)
            ..close(),
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                color.withValues(alpha: .19),
                color.withValues(alpha: 0),
              ],
            ).createShader(plot),
        );
      }
      canvas.drawPath(
        line,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
    }

    drawSeries(blue, (sample) => sample.down);
    drawSeries(accent, (sample) => sample.up, fill: true);
    if (active case final point?) {
      final x = xAt(point);
      canvas.drawLine(
        Offset(x, plot.top),
        Offset(x, plot.bottom),
        Paint()..color = muted,
      );
      canvas.drawCircle(Offset(x, yAt(point.down)), 3, Paint()..color = blue);
      canvas.drawCircle(Offset(x, yAt(point.up)), 3, Paint()..color = accent);
    }
  }

  @override
  bool shouldRepaint(_NetworkPainter oldDelegate) =>
      oldDelegate.samples != samples ||
      oldDelegate.ceiling != ceiling ||
      oldDelegate.active != active;
}
