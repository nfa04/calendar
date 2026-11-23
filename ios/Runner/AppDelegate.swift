import Flutter
import UIKit
import flutter_local_notifications
import workmanager_apple

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// Must match the task name in lib/reminders.dart and the
  /// BGTaskSchedulerPermittedIdentifiers entry in Info.plist.
  static let reminderTask = "org.nfa04.calendar.reminders"

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Reminder notifications show (and can be tapped) while the app is open.
    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate
    // Background refresh that reschedules reminders; iOS decides when it
    // really runs, at the earliest an hour after the last time.
    WorkmanagerPlugin.registerPeriodicTask(
      withIdentifier: AppDelegate.reminderTask, earliestBeginInSeconds: 3600)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    // The background engines (refresh task, notification taps) need the
    // plugins too.
    FlutterLocalNotificationsPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    WorkmanagerPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}
