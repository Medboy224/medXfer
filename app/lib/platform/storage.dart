/// Where received files go on Android (WP-B.4, decision J2 of the J6b plan): medXfer/ at the
/// root of the shared storage, sorted by type, with the access to all files; Download/medXfer/
/// without it. The desktops keep the core's folder (Downloads/medXfer).
library;

import 'dart:io';

import 'folders.dart' show platformChannel;

/// English category subfolders matching Go's pkg/engine/category.go (#459, STO-10).
/// Kept language-independent so changing UI locale never splits received files.
const typeFolders = (
  images: 'Images',
  videos: 'Videos',
  audio: 'Audio',
  apps: 'Apps',
  documents: 'Documents',
  folders: 'Folders',
  other: 'Other',
);

const _images = {'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'heif', 'bmp', 'tif', 'tiff', 'dng', 'avif', 'svg', 'ico', 'raw', 'cr2', 'nef', 'arw'};
const _videos = {'mp4', 'mkv', 'mov', 'avi', 'webm', '3gp', 'm4v', 'ts', 'wmv', 'flv', 'mpeg', 'mpg', 'ogv'};
const _audio = {'mp3', 'm4a', 'aac', 'flac', 'wav', 'ogg', 'opus', 'wma', 'amr', 'mid', 'midi', 'aiff', 'aif', 'alac'};
const _apps = {'apk', 'apks', 'xapk', 'apkm'};
const _documents = {'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'odt', 'ods', 'odp', 'txt', 'rtf', 'csv', 'md', 'epub', 'mobi', 'azw', 'azw3', 'fb2', 'djvu', 'pages', 'numbers', 'key'};

/// The category subfolder of one file, by its extension.
String typeFolderOf(String path) {
  final name = path.replaceAll('\\', '/').split('/').last.toLowerCase();
  final dot = name.lastIndexOf('.');
  final ext = dot <= 0 || dot == name.length - 1 ? '' : name.substring(dot + 1);
  if (_images.contains(ext)) return typeFolders.images;
  if (_videos.contains(ext)) return typeFolders.videos;
  if (_audio.contains(ext)) return typeFolders.audio;
  if (_apps.contains(ext)) return typeFolders.apps;
  if (_documents.contains(ext)) return typeFolders.documents;
  return typeFolders.other;
}

/// The subfolder where all items of an offer land under the receive root, or '' when items
/// span multiple categories (#459).
String typeFolderFor(List<String> paths) {
  if (paths.isEmpty) return '';
  String folderOf(String p) => p.replaceAll('\\', '/').contains('/') ? typeFolders.folders : typeFolderOf(p);
  final first = folderOf(paths.first);
  return paths.every((p) => folderOf(p) == first) ? first : '';
}

abstract interface class ReceiveStorage {
  /// Android: the received files are sorted, and the access to all files may be asked.
  bool get supported;

  /// Whether the access to all files is granted (medXfer/ at the root).
  Future<bool> allFiles();

  /// Opens the system's page of that access; true once granted.
  Future<bool> askAllFiles();

  /// medXfer/ at the root, or Download/medXfer/.
  Future<String> root();
}

class NoReceiveStorage implements ReceiveStorage {
  const NoReceiveStorage();

  @override
  bool get supported => false;

  @override
  Future<bool> allFiles() async => true;

  @override
  Future<bool> askAllFiles() async => true;

  @override
  Future<String> root() async => '';
}

class AndroidReceiveStorage implements ReceiveStorage {
  const AndroidReceiveStorage();

  @override
  bool get supported => true;

  @override
  Future<bool> allFiles() async => await platformChannel.invokeMethod<bool>('allFiles') ?? false;

  @override
  Future<bool> askAllFiles() async => await platformChannel.invokeMethod<bool>('askAllFiles') ?? false;

  @override
  Future<String> root() async => (await platformChannel.invokeMethod<String>('downloadDir'))!;
}

ReceiveStorage systemReceiveStorage() => Platform.isAndroid ? const AndroidReceiveStorage() : const NoReceiveStorage();
