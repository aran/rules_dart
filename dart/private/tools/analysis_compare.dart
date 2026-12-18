// Compares two analyses written as `dart analyze --format=json` writes them,
// their files named alike: what one reports that the other does not.
//
// Only what is known to differ upstream is left out of the comparison: the
// order of the diagnostics, and a context message's offsets, which
// `dart analyze` writes as 0 (it looks the file up by its `file:` URI rather
// than its path); its line and column are compared.
import 'dart:convert';

/// Each diagnostic of [ours] that [theirs] lacks, and of [theirs] that
/// [ours] lacks, as `+ <json>` and `- <json>` lines: empty when they agree.
List<String> differences(
  Map<String, Object?> ours,
  Map<String, Object?> theirs,
) {
  final mine = _normal(ours), other = _normal(theirs);
  return [
    for (final d in _minus(mine, other)) '+ $d',
    for (final d in _minus(other, mine)) '- $d',
  ];
}

/// [a] less one of each of [b], counting repeats.
List<String> _minus(List<String> a, List<String> b) {
  final left = <String, int>{};
  for (final d in b) {
    left[d] = (left[d] ?? 0) + 1;
  }
  final rest = <String>[];
  for (final d in a) {
    final n = left[d] ?? 0;
    if (n > 0) {
      left[d] = n - 1;
    } else {
      rest.add(d);
    }
  }
  return rest;
}

List<String> _normal(Map<String, Object?> report) => [
  for (final d in report['diagnostics'] as List)
    jsonEncode(_withoutContextOffsets(d as Map<String, Object?>)),
]..sort();

Map<String, Object?> _withoutContextOffsets(Map<String, Object?> d) => {
  for (final MapEntry(:key, :value) in d.entries)
    key: key == 'contextMessages'
        ? [
            for (final m in value as List)
              {
                ...(m as Map).cast<String, Object?>(),
                'location': _withoutOffsets(
                  (m['location'] as Map).cast<String, Object?>(),
                ),
              },
          ]
        : value,
};

Map<String, Object?> _withoutOffsets(Map<String, Object?> location) => {
  'file': location['file'],
  'range': {
    for (final MapEntry(:key, :value)
        in (location['range'] as Map).cast<String, Object?>().entries)
      key: {
        for (final MapEntry(:key, :value)
            in (value as Map).cast<String, Object?>().entries)
          if (key != 'offset') key: value,
      },
  },
};
