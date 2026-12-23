/// Active requests visible to the household. These rows contain no member information.
class HouseholdRequests {
  final Map<String, String> _statuses;
  const HouseholdRequests.empty() : _statuses = const {};
  HouseholdRequests.fromResponse(Map response)
      : _statuses = {
          for (final row in ((response['household'] ?? response['requests']) as List? ?? const []).whereType<Map>())
            if (activeStatuses.contains(row['status'])) key(row): row['status'] as String,
        };

  static const activeStatuses = {'pending', 'accepted', 'not_found', 'added'};
  static String key(Map r) {
    final type = switch (r['media_type']) { 'tv' || 'show' || 'series' => 'tv', _ => 'movie' };
    return '$type:${r['tmdb_id']}:${r['season'] ?? 0}-${r['episode'] ?? 0}';
  }

  String? status(int id, String type, {int season = 0, int episode = 0}) {
    final prefix = '$type:$id:';
    final exact = _statuses['$prefix$season-$episode'];
    if (exact != null || type != 'tv') return exact;
    for (final scope in [if (episode != 0) '$season-0', if (season != 0 || episode != 0) '0-0']) {
      final parent = _statuses['$prefix$scope'];
      if (parent != null && parent != 'added') return parent;
    }
    return null;
  }
}
