final _bitrateSuffix = RegExp(r' \[\d+k\]$', caseSensitive: false);
final _original = RegExp(
  r'\s+(?:\(original\)|original\b)',
  caseSensitive: false,
);

String? audioTrackName(String? value) {
  final name = value?.trim().replaceFirst(_bitrateSuffix, '');
  if (name == null ||
      name.isEmpty ||
      name.toLowerCase() == 'und' ||
      name.toLowerCase().startsWith('unknown')) {
    return null;
  }
  return name;
}

bool isOriginalAudio(String label) => _original.hasMatch(label);

String audioTrackLabel(
  String? title,
  String? language, {
  String? manifestLabel,
}) {
  final name = audioTrackName(manifestLabel) ?? audioTrackName(title);
  final code = audioTrackName(language);
  if (name == null) return code ?? 'Audio';
  if (isOriginalAudio(name)) {
    return '${name.replaceFirst(_original, '')} (original)';
  }
  if (manifestLabel != null ||
      code == null ||
      name.toLowerCase() == code.toLowerCase()) {
    return name;
  }
  return '$name - $code';
}

String captionTrackLabel(String label, String? url) {
  final name = label.toLowerCase();
  Map<String, String>? query;
  try {
    query = url == null ? null : Uri.tryParse(url)?.queryParameters;
    if (query?['tlang']?.isNotEmpty == true) {
      return name.contains('translated') ? label : '$label (translated)';
    }
    if (query?['kind'] == 'asr' && !name.contains('auto-generated')) {
      return '$label (auto-generated)';
    }
  } on FormatException {
    return label;
  }
  return label;
}
