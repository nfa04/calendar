import 'dart:io';

/// Deletes a test's temporary folder. On Windows a file that is still open
/// (a test's SQLite database, kept by a singleton) can't be deleted, and that
/// says nothing about the test, so the folder is left for the system to clear.
void deleteTempDir(Directory dir) {
  try {
    dir.deleteSync(recursive: true);
  } on FileSystemException {
    if (!Platform.isWindows) rethrow;
  }
}
