import 'dart:io' show Platform;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'effects_settings.dart';

/// The sounds and taps of a real notebook: a leaf turning, a pen scratching.
/// Everything here is optional (see [EffectsSettings]) and fails quietly, so
/// a device without audio just stays silent.
class PaperSounds {
  PaperSounds._();
  static final PaperSounds instance = PaperSounds._();

  /// Silent under `flutter test`, where there is no audio plugin; set it to
  /// switch the sounds off on other platforms without audio.
  static bool disabled = !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  AudioPlayer? _turn, _pen;
  bool _penReady = false, _penRunning = false;
  DateTime _lastVolume = DateTime.fromMillisecondsSinceEpoch(0);
  double _volume = 0;

  bool _contextSet = false;

  /// Effects should sit quietly on top of whatever she is listening to,
  /// and follow the silent switch, rather than stopping her music.
  Future<void> _setUp() async {
    if (_contextSet) return;
    _contextSet = true;
    await AudioPlayer.global.setAudioContext(AudioContext(
      iOS: AudioContextIOS(category: AVAudioSessionCategory.ambient),
      android: const AudioContextAndroid(
        // Not `assistanceSonification`: that rides the system/touch-sound
        // stream, which many tablets keep at zero. Game usage follows the
        // normal media volume.
        contentType: AndroidContentType.sonification,
        usageType: AndroidUsageType.game,
        audioFocus: AndroidAudioFocus.none,
      ),
    ));
  }

  Future<void> _guard(Future<void> Function() body) async {
    try {
      await body();
    } catch (e) {
      debugPrint('Paper sounds unavailable: $e');
    }
  }

  /// A page is being turned: the rustle and a light tap.
  void pageTurn() {
    final fx = EffectsSettings.instance;
    if (fx.haptics) HapticFeedback.lightImpact();
    if (!fx.sounds || disabled) return;
    _guard(() async {
      await _setUp();
      // The default release mode frees the player when the clip ends, and a
      // low-latency player then never plays again on Android. Keep the source
      // loaded (ReleaseMode.stop) and restart it from the top each time.
      var p = _turn;
      if (p == null) {
        p = _turn = AudioPlayer();
        await p.setReleaseMode(ReleaseMode.stop);
        await p.setVolume(0.8);
        await p.setSource(AssetSource('sounds/page_turn.wav'));
      }
      await p.stop();
      await p.resume();
    });
  }

  // --- Pen ---------------------------------------------------------------------

  /// The pen touched the paper: start a quiet scratch.
  void penDown() {
    if (!EffectsSettings.instance.writingSound || disabled) return;
    _guard(() async {
      await _setUp();
      final p = _pen ??= AudioPlayer();
      if (!_penReady) {
        await p.setReleaseMode(ReleaseMode.loop);
        await p.setSource(AssetSource('sounds/pen_scratch.wav'));
        _penReady = true;
      }
      _volume = 0.04;
      await p.setVolume(_volume);
      _penRunning = true;
      await p.resume();
      // The stroke may have ended while the sound was starting.
      if (!_penRunning) await p.pause();
    });
  }

  /// The pen is moving at [speed] logical pixels per second: faster is
  /// louder. Updated only now and then, since each change crosses to the
  /// platform.
  void penSpeed(double speed) {
    final p = _pen;
    if (p == null || !_penRunning) return;
    final now = DateTime.now();
    if (now.difference(_lastVolume).inMilliseconds < 45) return;
    _lastVolume = now;
    final target = (speed / 2200).clamp(0.03, 0.35);
    _volume += (target - _volume) * 0.5; // eased, so it doesn't flutter
    _guard(() => p.setVolume(_volume));
  }

  /// The pen lifted.
  void penUp() {
    _penRunning = false;
    final p = _pen;
    if (p == null) return;
    _guard(p.pause);
  }
}
