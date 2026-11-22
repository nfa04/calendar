import 'package:sqflite/sqlite_api.dart';

DatabaseFactory webDatabaseFactory() =>
    throw UnsupportedError('Web database is only available on the web');
