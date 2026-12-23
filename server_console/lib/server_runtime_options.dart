const _flags = <String, (String, bool)>{
  'hardwareAcceleration': ('CV_NO_HWENC', false),
  'hdrToneMapping': ('CV_NO_TONEMAP', false),
  'httpAccessLog': ('CV_ACCESS_LOG', true),
  'autoIndex': ('CV_NO_AUTOPILOT', false),
  'prepareSegments': ('CV_NO_SEGMENTS', false),
  'segmentsNightOnly': ('CV_SEGMENTS_NIGHT', true),
  'prepareSubtitles': ('CV_NO_SUBS_PREFETCH', false),
};

const _numbers = <String, (String, int, int)>{
  'gpuSessions': ('CV_NVENC_MAX', 1, 16),
  'cpuSessions': ('CV_SOFTWARE_MAX', 1, 12),
  'toneMapSessions': ('CV_TONEMAP_MAX', 1, 8),
  'apiThreads': ('CV_THREADS', 4, 64),
  'autoIndexSeconds': ('CV_AUTOPILOT_TICK', 10, 300),
  'retainedBackups': ('CV_BACKUP_KEEP', 0, 20),
  'imageCacheMiB': ('CV_IMAGES_MAX_MB', 0, 16384),
};

bool validRuntimeSetting(String key, Object? value) {
  if (_flags.containsKey(key)) return value == null || value is bool;
  if (_numbers[key] case (_, final min, final max)) {
    return value == null || value is int && value >= min && value <= max;
  }
  return key == 'ffmpegPath' &&
      (value == null ||
          value is String &&
              RegExp(
                r'^(?:[a-zA-Z]:[\\/]|\\\\[^\\]+\\[^\\]+)',
              ).hasMatch(value) &&
              RegExp(
                r'[\\/]ffmpeg\.exe$',
                caseSensitive: false,
              ).hasMatch(value) &&
              !RegExp(r'[\x00-\x1f"<>|]').hasMatch(value));
}

Map<String, Object> runtimeSettingsFrom(Object? stored) => {
  if (stored is Map)
    for (final entry in stored.entries)
      if (entry.key is String &&
          entry.value != null &&
          validRuntimeSetting(entry.key as String, entry.value))
        entry.key as String: entry.value as Object,
};

Map<String, String> runtimeEnvironment(Map<String, Object> values) => {
  for (final MapEntry(key: key, value: (variable, whenEnabled))
      in _flags.entries)
    if (values[key] case final bool enabled)
      variable: enabled == whenEnabled ? '1' : '0',
  for (final MapEntry(key: key, value: (variable, _, _)) in _numbers.entries)
    if (values[key] case final int value) variable: '$value',
  if (values['ffmpegPath'] case final String path) 'CV_FFMPEG': path,
};
