import 'dart:math';
import '../../domain/interfaces/playlist_strategy.dart';
import '../../domain/models/photo_entry.dart';

/// Plain random order, like shuffling a deck of cards (24 Dec 2026).
///
/// Every photo is shown once, in a random order, before any photo repeats.
/// Then the deck is shuffled again; the photo just shown never comes first in
/// the new round. A photo added mid-round goes into the rest of the current
/// round at a random place; a removed photo simply drops out. File dates play
/// no part, so recently copied or repaired files are not favoured.
class ShuffledDeckStrategy implements PlaylistStrategy {
  final Random _random = Random();
  final List<String> _deck = [];
  final Set<String> _shownThisRound = {};
  String? _last;

  @override
  String get id => 'shuffled_deck';

  @override
  String get name => 'Shuffle';

  @override
  PhotoEntry? nextPhoto(List<PhotoEntry> availablePhotos) {
    if (availablePhotos.isEmpty) return null;
    final byPath = {for (final p in availablePhotos) p.file.path: p};

    // Drop removed photos; slot new ones into the rest of this round.
    _deck.removeWhere((path) => !byPath.containsKey(path));
    _shownThisRound.removeWhere((path) => !byPath.containsKey(path));
    for (final path in byPath.keys) {
      if (!_deck.contains(path) && !_shownThisRound.contains(path)) {
        _deck.insert(_random.nextInt(_deck.length + 1), path);
      }
    }

    if (_deck.isEmpty) {
      // Round finished: shuffle everything again.
      _shownThisRound.clear();
      _deck.addAll(byPath.keys);
      _deck.shuffle(_random);
      if (_deck.length > 1 && _deck.first == _last) {
        final swap = 1 + _random.nextInt(_deck.length - 1);
        final t = _deck[0]; _deck[0] = _deck[swap]; _deck[swap] = t;
      }
    }

    final path = _deck.removeAt(0);
    _shownThisRound.add(path);
    _last = path;
    return byPath[path];
  }
}
