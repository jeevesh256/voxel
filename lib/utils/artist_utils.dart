class ArtistUtils {
  // A list of common band names that contain '&', 'and', 'x', etc.
  // These will be protected from being split apart by the split regex.
  static const List<String> _protectedBands = [
    'aly & aj',
    'earth, wind & fire',
    'simon & garfunkel',
    'hall & oates',
    'mumford & sons',
    'the mamas & the papas',
    'kool & the gang',
    'sly & the family stone',
    'peaches & herb',
    'brooks & dunn',
    'florence + the machine',
    'marvin gaye & tammi terrell',
    'captain & tennille',
    'ike & tina turner',
    'peter, paul and mary',
    'peter, paul & mary',
    'kc and the sunshine band',
    'kc & the sunshine band',
    'the jesus and mary chain',
    'the jesus & mary chain',
    'echo & the bunnymen',
    'fitz and the tantrums',
    'fitz & the tantrums',
    'hotei & brian setzer',
    'brian setzer & hotei',
    'tegan and sara',
    'tegan & sara',
    'shovels & rope',
    'chloe x halle',
  ];

  static final RegExp _splitRegex = RegExp(
    r'\s*,\s*|\s*&\s*|\s+(?:feat\.?|ft\.?|x|vs\.?)\s+',
    caseSensitive: false,
  );

  /// Splits a compound artist string into individual artists, 
  /// preserving known band names that contain delimiters (like 'Aly & AJ').
  static List<String> splitArtists(String rawArtist) {
    if (rawArtist.trim().isEmpty) return [];

    String processed = rawArtist;
    final Map<String, String> placeholders = {};
    
    int counter = 0;
    for (final band in _protectedBands) {
      final regex = RegExp(r'\b' + RegExp.escape(band) + r'\b', caseSensitive: false);
      processed = processed.replaceAllMapped(regex, (match) {
        final placeholder = '___BAND_${counter++}___';
        placeholders[placeholder] = match.group(0)!;
        return placeholder;
      });
    }

    return processed
        .split(_splitRegex)
        .map((s) {
          String restored = s;
          placeholders.forEach((placeholder, original) {
            restored = restored.replaceAll(placeholder, original);
          });
          return restored.trim();
        })
        .where((s) => s.isNotEmpty)
        .toList();
  }
}
