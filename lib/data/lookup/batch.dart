/// Runs [work] on every item, up to [workers] at a time, in list order.
/// Stops handing out new items as soon as [stop] says so (items already
/// started finish). The network gate keeps a polite gap between requests to
/// each service, so several workers never hammer one of them.
Future<void> runInParallel<T>(
  List<T> items,
  Future<void> Function(T item) work, {
  int workers = 4,
  bool Function()? stop,
}) async {
  var next = 0;
  Future<void> worker() async {
    while (next < items.length && !(stop?.call() ?? false)) {
      final item = items[next++];
      await work(item);
    }
  }

  await Future.wait([for (var i = 0; i < workers; i++) worker()]);
}
