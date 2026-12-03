import 'package:flutter_test/flutter_test.dart';
import 'package:watchedledger/core/sanitise.dart';

void main() {
  group('cleanTitle', () {
    test('trims and collapses whitespace', () {
      expect(cleanTitle('  The   Matrix \n'), 'The Matrix');
    });

    test('removes control, zero-width and bidi override characters', () {
      expect(cleanTitle('Dune\u0000\u200B Part\u202E Two\uFEFF'),
          'Dune Part Two');
    });

    test('caps length without splitting emoji', () {
      final long = '${'a' * 299}😀😀';
      final cleaned = cleanTitle(long);
      expect(cleaned.length, lessThanOrEqualTo(kMaxTitleLength));
      expect(cleaned, 'a' * 299);
    });
  });

  group('keys', () {
    test('sortKey drops leading article and punctuation', () {
      expect(sortKey('The Matrix'), 'matrix');
      expect(sortKey('A Quiet Place'), 'quiet place');
      expect(sortKey('Spider-Man: No Way Home'), 'spider man no way home');
    });

    test('matchKey treats spacing, case and accents as equal', () {
      expect(matchKey('Spider-Man'), matchKey('spiderman'));
      expect(matchKey('Amélie'), matchKey('AMELIE'));
      expect(matchKey('Fast & Furious'), matchKey('fast and furious'));
    });

    test('a title that is only an article is kept', () {
      expect(sortKey('A'), 'a');
    });
  });

  group('tidyTitleCase (titles saved as typed)', () {
    test("owner's example: all lowercase becomes Title Case", () {
      expect(tidyTitleCase('a bronx tale'), 'A Bronx Tale');
      expect(tidyTitleCase('the lord of the rings'), 'The Lord of the Rings');
      expect(tidyTitleCase("schindler's list"), "Schindler's List");
      expect(tidyTitleCase('spider-man'), 'Spider-Man');
      expect(tidyTitleCase('rocky ii'), 'Rocky II');
      expect(tidyTitleCase('alien: the director cut'), 'Alien: The Director Cut');
      expect(tidyTitleCase('what we do in the shadows'),
          'What We Do in the Shadows');
    });

    test('ALL CAPS is tidied too', () {
      expect(tidyTitleCase('TOP GUN MAVERICK'), 'Top Gun Maverick');
    });

    test('deliberate capitals and numbers are left alone', () {
      expect(tidyTitleCase('iCarly'), 'iCarly');
      expect(tidyTitleCase('The Bear'), 'The Bear');
      expect(tidyTitleCase('1917'), '1917');
      expect(tidyTitleCase('  amélie  '), 'Amélie');
    });
  });
}
