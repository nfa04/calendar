import 'package:workmanager/workmanager.dart';

/// The system's periodic background task that plans the reminders again.
/// Apart from [Reminders] so tests can stand in for it: on Linux the real one
/// installs a systemd timer, whatever platform a test pretends to be on.
abstract interface class BackgroundTask {
  Future<void> register();
  Future<void> cancel();
}

class WorkmanagerTask implements BackgroundTask {
  const WorkmanagerTask(this.name, this.callback);

  /// The task's name, and on iOS its BGTaskScheduler id.
  final String name;

  /// The top-level function the system runs.
  final Function callback;

  @override
  Future<void> register() async {
    await Workmanager().initialize(callback);
    await Workmanager().registerPeriodicTask(
      name,
      name,
      frequency: const Duration(hours: 1),
      initialDelay: const Duration(hours: 1),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  }

  @override
  Future<void> cancel() => Workmanager().cancelByUniqueName(name);
}

/// Does nothing: what tests get unless they bring their own.
class NoBackgroundTask implements BackgroundTask {
  const NoBackgroundTask();
  @override
  Future<void> register() async {}
  @override
  Future<void> cancel() async {}
}
