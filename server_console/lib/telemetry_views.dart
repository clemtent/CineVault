import 'package:flutter/material.dart';
import 'controller.dart';
import 'i18n.dart';
import 'regie_theme.dart' as theme;

export 'performance_view.dart' show DetailedTelemetry;

const _gold = theme.accent,
    _green = theme.green,
    _muted = theme.muted,
    _line = theme.line;

class ProcessesView extends StatelessWidget {
  const ProcessesView({super.key, required this.snapshot, required this.query});
  final Json snapshot;
  final String query;
  bool match(Json row) =>
      query.isEmpty ||
      row.toString().toLowerCase().contains(query.toLowerCase());
  @override
  Widget build(BuildContext context) {
    final processes = objects(snapshot['processes']).where(match).toList();
    final requests = [
      for (final pool in objects(snapshot['capacities']))
        for (final r in objects(pool['requests'])) {...r, 'lane': pool['name']},
    ].where(match).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          tr('Processus et travailleurs'),
          style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        Text(
          tr(
            'Serveur et sous-processus réels · consommation CPU, mémoire et entrées/sorties',
          ),
          style: const TextStyle(color: _muted, fontSize: 11),
        ),
        const SizedBox(height: 16),
        if (processes.isEmpty)
          _panel(
            Text(
              tr('Les mesures des processus apparaîtront après connexion.'),
              style: const TextStyle(color: _muted),
            ),
          ),
        for (final p in processes)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _panel(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.memory, color: _gold, size: 21),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          '${p['role'] ?? p['name']}',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        'PID ${p['pid']}',
                        style: const TextStyle(color: _muted, fontSize: 10),
                      ),
                    ],
                  ),
                  const SizedBox(height: 13),
                  Wrap(
                    spacing: 22,
                    runSpacing: 8,
                    children: [
                      _value('CPU', tr('{n} %', {'n': '${p['cpu']}'})),
                      _value(tr('Mémoire'), _bytes(number(p['ram']))),
                      _value(tr('Fils'), '${p['threads']}'),
                      _value(
                        RegieLang.isEn ? 'Read' : 'Lecture',
                        '${_bytes(number(p['read_bps']))}/s',
                      ),
                      _value(
                        tr('Écriture'),
                        '${_bytes(number(p['write_bps']))}/s',
                      ),
                      _value(tr('État'), '${p['state']}'),
                    ],
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 20),
        Text(
          tr('Requêtes actuellement servies'),
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 12),
        if (requests.isEmpty)
          _panel(
            Text(
              tr('Aucune requête active signalée.'),
              style: const TextStyle(color: _muted),
            ),
          ),
        for (final r in requests.take(60))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _panel(
              Row(
                children: [
                  const Icon(Icons.route_outlined, color: _green, size: 18),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${r['path']}',
                          style: const TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 11,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${r['worker']}',
                          style: const TextStyle(color: _muted, fontSize: 10),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '${r['seconds']} s',
                    style: const TextStyle(color: _gold),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        _panel(
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              tr('Tous les fils du serveur'),
              style: const TextStyle(fontSize: 14),
            ),
            subtitle: Text(
              _threadCount(objects(snapshot['threads_detail']).length),
              style: const TextStyle(color: _muted, fontSize: 11),
            ),
            children: [
              for (final t in objects(snapshot['threads_detail']).where(match))
                ListTile(
                  dense: true,
                  title: Text(
                    '${t['name']}',
                    style: const TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 11,
                    ),
                  ),
                  trailing: Text(
                    '#${t['id']}',
                    style: const TextStyle(color: _muted, fontSize: 10),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

Widget _value(String label, String value) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    Text(label, style: const TextStyle(color: _muted, fontSize: 9)),
    const SizedBox(height: 4),
    Text(value, style: const TextStyle(fontSize: 12)),
  ],
);
Widget _panel(Widget child) => Container(
  width: double.infinity,
  padding: const EdgeInsets.all(20),
  decoration: BoxDecoration(
    color: theme.panel,
    border: Border.all(color: _line),
    borderRadius: BorderRadius.circular(theme.radiusMd),
  ),
  child: child,
);
// « fils » est invariable en français ; l'anglais distingue 1 thread.
String _threadCount(int n) => RegieLang.isEn && n == 1
    ? tr('1 fil')
    : tr('{n} fils', {'n': n});
String _bytes(double n) => n >= 1073741824
    ? '${(n / 1073741824).toStringAsFixed(1)} ${cvUnit('Gio')}'
    : n >= 1048576
    ? '${(n / 1048576).toStringAsFixed(1)} ${cvUnit('Mio')}'
    : n >= 1024
    ? '${(n / 1024).toStringAsFixed(0)} ${cvUnit('Kio')}'
    : '${n.toInt()} ${cvUnit('o')}';
