import 'package:clipious/player/models/track_labels.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'audio labels identify original audio without inferring it from order',
    () {
      expect(
        audioTrackLabel('English original [129k]', 'en'),
        'English (original)',
      );
      expect(
        audioTrackLabel(null, 'en-us', manifestLabel: 'English (US) original'),
        'English (US) (original)',
      );
      expect(audioTrackLabel('Spanish', 'es'), 'Spanish - es');
      expect(audioTrackLabel(null, 'en'), 'en');
    },
  );

  test(
    'caption labels distinguish authored, generated and translated tracks',
    () {
      expect(captionTrackLabel('English', '/captions?lang=en'), 'English');
      expect(
        captionTrackLabel('English (auto-generated)', '/captions?kind=asr'),
        'English (auto-generated)',
      );
      expect(
        captionTrackLabel('English', '/captions?kind=asr'),
        'English (auto-generated)',
      );
      expect(
        captionTrackLabel('Spanish', '/captions?kind=asr&tlang=es'),
        'Spanish (translated)',
      );
      expect(
        captionTrackLabel('Spanish (auto-translated)', '/captions?tlang=es'),
        'Spanish (auto-translated)',
      );
    },
  );
}
