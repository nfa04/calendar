import 'package:sqflite/sqlite_api.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

DatabaseFactory webDatabaseFactory() => databaseFactoryFfiWebNoWebWorker;
