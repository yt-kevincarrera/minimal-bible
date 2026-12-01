import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/bible_catalog.dart';
import '../data/bible_editions.dart';
import 'providers.dart';
import 'tts_controller.dart';

final installedEditionsProvider = FutureProvider<List<BibleEdition>>((
  ref,
) async {
  ref.watch(bibleLibraryRevisionProvider);
  final db = await ref.watch(databaseProvider.future);
  return BibleEditionStore(db.db).installed();
});

final bibleCatalogProvider = FutureProvider<List<CatalogEdition>>(
  (_) => fetchBibleCatalog(bibleCatalogUrl),
);

final bibleDownloadEstimateProvider = FutureProvider.autoDispose
    .family<({int bytes, bool hasChanges}), CatalogEdition>((
      ref,
      edition,
    ) async {
      ref.watch(bibleLibraryRevisionProvider);
      final db = await ref.watch(databaseProvider.future);
      return edition.estimate(db.db);
    });

class BibleDownloadProgress {
  const BibleDownloadProgress(
    this.id, {
    this.completed = 0,
    this.total = 0,
    this.failed = false,
  });
  final String id;
  final int completed;
  final int total;
  final bool failed;
}

class BibleDownloads extends Notifier<BibleDownloadProgress?> {
  @override
  BibleDownloadProgress? build() => null;

  Future<bool> download(CatalogEdition edition) async {
    if (state != null && !state!.failed) return false;
    final id = edition.info.id;
    state = BibleDownloadProgress(id);
    try {
      final db = await ref.read(databaseProvider.future);
      await installBibleEdition(db.db, edition, (verified, total) {
        state = BibleDownloadProgress(id, completed: verified, total: total);
      });
      if ((await ref.read(activeEditionProvider.future))?.id == id) {
        await ref.read(ttsControllerProvider.notifier).stop();
      }
      ref.read(bibleLibraryRevisionProvider.notifier).state++;
      state = null;
      return true;
    } catch (_) {
      state = BibleDownloadProgress(id, failed: true);
      ref.invalidate(bibleDownloadEstimateProvider(edition));
      return false;
    }
  }

  Future<void> select(BibleEdition edition) async {
    final db = await ref.read(databaseProvider.future);
    await ref.read(ttsControllerProvider.notifier).stop();
    await BibleEditionStore(db.db).select(edition);
    ref.read(bibleLibraryRevisionProvider.notifier).state++;
  }
}

final bibleDownloadsProvider =
    NotifierProvider<BibleDownloads, BibleDownloadProgress?>(
      BibleDownloads.new,
    );
