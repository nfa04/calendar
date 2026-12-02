import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Whether the request failure [e] means the device has no connection at
/// all: nothing worth reporting, saved events are shown quietly. Anything
/// else (a connection refused by a firewall, dropped halfway, Google slow)
/// is said, so a calendar never just stops updating without a word.
bool isNoConnection(Object? e) {
  // A browser only says that the fetch failed ("Failed to fetch", "Load
  // failed", "NetworkError when attempting to fetch resource.").
  if (kIsWeb) return e is http.ClientException;
  if (e is! SocketException && e is! http.ClientException) return false;
  final s = '$e';
  return const [
    'Failed host lookup',
    'Network is unreachable',
    'Network is down',
    'No route to host',
    'Software caused connection abort',
    'Connection failed',
    'not connected to the internet',
  ].any(s.contains);
}

/// [e] in words for people: without the request's address, which is long,
/// changes with every week shown (so the same problem would be reported
/// over and over) and contains the calendar's id, an email address.
String describeFailure(Object e) => switch (e) {
      SocketException(:final message, :final osError) =>
        osError == null ? message : '$message (${osError.message})',
      http.ClientException(:final message) => message,
      _ => '$e',
    };
