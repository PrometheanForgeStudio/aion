import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'background_jobs.dart';


export 'background_jobs.dart' show callbackDispatcher;
export 'background_jobs.dart' show cancelBackgroundScrape;
export 'background_jobs.dart' show startBackgroundScrape;

/// Durable background enqueue for the artwork scrape; injectable so tests can swap in a no-op.
class BackgroundScrapeService {
  Future<void> start() => startBackgroundScrape();
  Future<void> cancel() => cancelBackgroundScrape();
}

final backgroundScrapeServiceProvider = Provider<BackgroundScrapeService>(
  (ref) => BackgroundScrapeService(),
);

/// Headless entrypoint invoked by WorkManager for every durable AION job.
/// `main.dart` registers it once; `background_jobs.dart` dispatches by task.